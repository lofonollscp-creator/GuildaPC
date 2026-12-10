# SPDX-License-Identifier: Apache-2.0
r"""The per-user named pipe ``\\.\pipe\guilda-core-<SID>`` (ADR-0003, ADR-0014). Windows only.

* The DACL grants access to the user's own SID and nobody else (not even Administrators or SYSTEM: the
  daemon is the user's, and an administrator who wants in can read the user's files anyway).
* ``FILE_FLAG_FIRST_PIPE_INSTANCE`` makes the daemon fail instead of sharing a name someone else created
  first (pipe squatting); ``PIPE_REJECT_REMOTE_CLIENTS`` keeps it local.
* Handles are overlapped, so one thread can wait in ReadFile while another writes (a synchronous pipe
  handle would serialise the two and deadlock).
"""

from __future__ import annotations

import asyncio
import contextlib
import ctypes
import logging
import sys
from collections.abc import Callable, Coroutine
from ctypes import wintypes
from typing import Any

from guilda_core.rpc import BlockingChannel, Channel

log = logging.getLogger("guilda_core.winpipe")

PIPE_PREFIX = r"\\.\pipe\guilda-core-"
MAX_INSTANCES = 8
BUFFER = 65536

PIPE_ACCESS_DUPLEX = 0x3
FILE_FLAG_OVERLAPPED = 0x40000000
FILE_FLAG_FIRST_PIPE_INSTANCE = 0x00080000
PIPE_REJECT_REMOTE_CLIENTS = 0x8
ERROR_BROKEN_PIPE = 109
ERROR_PIPE_BUSY = 231
ERROR_PIPE_CONNECTED = 535
ERROR_OPERATION_ABORTED = 995
ERROR_IO_PENDING = 997
ERROR_ACCESS_DENIED = 5
TOKEN_QUERY = 0x8
TOKEN_USER = 1
INVALID_HANDLE = ctypes.c_void_p(-1).value


class _Overlapped(ctypes.Structure):
    _fields_ = [("Internal", ctypes.c_size_t), ("InternalHigh", ctypes.c_size_t), ("Offset", wintypes.DWORD),
                ("OffsetHigh", wintypes.DWORD), ("hEvent", wintypes.HANDLE)]


class _SecurityAttributes(ctypes.Structure):
    _fields_ = [("nLength", wintypes.DWORD), ("lpSecurityDescriptor", ctypes.c_void_p),
                ("bInheritHandle", wintypes.BOOL)]


def _dlls() -> tuple[Any, Any]:
    if sys.platform != "win32":
        raise OSError("named pipes for guilda-core exist only on Windows")
    k32 = ctypes.WinDLL("kernel32", use_last_error=True)
    adv = ctypes.WinDLL("advapi32", use_last_error=True)
    k32.CreateNamedPipeW.argtypes = [wintypes.LPCWSTR, wintypes.DWORD, wintypes.DWORD, wintypes.DWORD,
                                     wintypes.DWORD, wintypes.DWORD, wintypes.DWORD, ctypes.c_void_p]
    k32.CreateNamedPipeW.restype = wintypes.HANDLE
    k32.ConnectNamedPipe.argtypes = [wintypes.HANDLE, ctypes.c_void_p]
    k32.DisconnectNamedPipe.argtypes = [wintypes.HANDLE]
    k32.CreateEventW.argtypes = [ctypes.c_void_p, wintypes.BOOL, wintypes.BOOL, wintypes.LPCWSTR]
    k32.CreateEventW.restype = wintypes.HANDLE
    k32.ReadFile.argtypes = [wintypes.HANDLE, ctypes.c_void_p, wintypes.DWORD, ctypes.c_void_p, ctypes.c_void_p]
    k32.WriteFile.argtypes = [wintypes.HANDLE, ctypes.c_void_p, wintypes.DWORD, ctypes.c_void_p, ctypes.c_void_p]
    k32.GetOverlappedResult.argtypes = [wintypes.HANDLE, ctypes.c_void_p, ctypes.POINTER(wintypes.DWORD),
                                        wintypes.BOOL]
    k32.CancelIoEx.argtypes = [wintypes.HANDLE, ctypes.c_void_p]
    k32.CloseHandle.argtypes = [wintypes.HANDLE]
    k32.GetCurrentProcess.restype = wintypes.HANDLE
    k32.LocalFree.argtypes = [ctypes.c_void_p]
    k32.LocalFree.restype = ctypes.c_void_p
    adv.OpenProcessToken.argtypes = [wintypes.HANDLE, wintypes.DWORD, ctypes.POINTER(wintypes.HANDLE)]
    adv.GetTokenInformation.argtypes = [wintypes.HANDLE, ctypes.c_int, ctypes.c_void_p, wintypes.DWORD,
                                        ctypes.POINTER(wintypes.DWORD)]
    adv.ConvertSidToStringSidW.argtypes = [ctypes.c_void_p, ctypes.POINTER(ctypes.c_void_p)]
    adv.ConvertStringSecurityDescriptorToSecurityDescriptorW.argtypes = [
        wintypes.LPCWSTR, wintypes.DWORD, ctypes.POINTER(ctypes.c_void_p), ctypes.c_void_p]
    return k32, adv


def _fail(what: str) -> OSError:
    code = ctypes.get_last_error()  # type: ignore[attr-defined,unused-ignore]
    return OSError(code, f"{what} failed (Windows error {code})")


def current_user_sid() -> str:
    k32, adv = _dlls()
    token = wintypes.HANDLE()
    if not adv.OpenProcessToken(k32.GetCurrentProcess(), TOKEN_QUERY, ctypes.byref(token)):
        raise _fail("OpenProcessToken")
    try:
        size = wintypes.DWORD(0)
        adv.GetTokenInformation(token, TOKEN_USER, None, 0, ctypes.byref(size))
        buffer = ctypes.create_string_buffer(size.value)
        if not adv.GetTokenInformation(token, TOKEN_USER, buffer, size, ctypes.byref(size)):
            raise _fail("GetTokenInformation")
        sid = ctypes.c_void_p.from_buffer(buffer).value  # TOKEN_USER.User.Sid is the first field
        text = ctypes.c_void_p()
        if not adv.ConvertSidToStringSidW(sid, ctypes.byref(text)):
            raise _fail("ConvertSidToStringSidW")
        try:
            return str(ctypes.wstring_at(text.value or 0))
        finally:
            k32.LocalFree(text)
    finally:
        k32.CloseHandle(token)


def pipe_name(sid: str | None = None) -> str:
    return PIPE_PREFIX + (sid or current_user_sid())


def security_descriptor(sid: str) -> str:
    """Protected DACL (``P``: nothing inherited) with one entry: generic all for the user."""
    return f"D:P(A;;GA;;;{sid})"


class PipeHandle:
    """One server instance of the pipe, created with an overlapped handle."""

    def __init__(self, name: str, sddl: str, *, first: bool) -> None:
        self._k32, adv = _dlls()
        descriptor = ctypes.c_void_p()
        if not adv.ConvertStringSecurityDescriptorToSecurityDescriptorW(sddl, 1, ctypes.byref(descriptor), None):
            raise _fail("ConvertStringSecurityDescriptorToSecurityDescriptorW")
        try:
            attributes = _SecurityAttributes(ctypes.sizeof(_SecurityAttributes), descriptor, False)
            mode = PIPE_ACCESS_DUPLEX | FILE_FLAG_OVERLAPPED | (FILE_FLAG_FIRST_PIPE_INSTANCE if first else 0)
            handle = self._k32.CreateNamedPipeW(name, mode, PIPE_REJECT_REMOTE_CLIENTS, MAX_INSTANCES, BUFFER, BUFFER,
                                                0, ctypes.byref(attributes))
        finally:
            self._k32.LocalFree(descriptor)
        if handle is None or handle == INVALID_HANDLE:
            code = ctypes.get_last_error()  # type: ignore[attr-defined,unused-ignore]
            if first and code == ERROR_ACCESS_DENIED:
                raise OSError(code, f"{name} already exists and belongs to another process: refusing to share it")
            raise OSError(code, f"CreateNamedPipeW failed (Windows error {code})")
        self.handle = handle
        self._closed = False

    def _wait(self, started: int, overlapped: _Overlapped, what: str) -> int:
        """Finish an overlapped call; returns bytes transferred, 0 at a broken pipe or cancellation."""
        k32 = self._k32
        try:
            if not started:
                code = ctypes.get_last_error()  # type: ignore[attr-defined,unused-ignore]
                if code in (ERROR_PIPE_CONNECTED,):
                    return 0
                if code in (ERROR_BROKEN_PIPE, ERROR_OPERATION_ABORTED):
                    return -1
                if code != ERROR_IO_PENDING:
                    raise OSError(code, f"{what} failed (Windows error {code})")
            done = wintypes.DWORD(0)
            if not k32.GetOverlappedResult(self.handle, ctypes.byref(overlapped), ctypes.byref(done), True):
                code = ctypes.get_last_error()  # type: ignore[attr-defined,unused-ignore]
                if code in (ERROR_BROKEN_PIPE, ERROR_OPERATION_ABORTED, ERROR_PIPE_CONNECTED):
                    return -1 if code != ERROR_PIPE_CONNECTED else 0
                raise OSError(code, f"{what} failed (Windows error {code})")
            return int(done.value)
        finally:
            k32.CloseHandle(overlapped.hEvent)

    def _overlapped(self) -> _Overlapped:
        event = self._k32.CreateEventW(None, True, False, None)
        if not event:
            raise _fail("CreateEventW")
        return _Overlapped(0, 0, 0, 0, event)

    def connect(self) -> bool:
        """Wait for a client; False if the wait was cancelled."""
        overlapped = self._overlapped()
        started = self._k32.ConnectNamedPipe(self.handle, ctypes.byref(overlapped))
        return self._wait(started, overlapped, "ConnectNamedPipe") >= 0

    def read(self, size: int) -> bytes:
        buffer = ctypes.create_string_buffer(size)
        overlapped = self._overlapped()
        started = self._k32.ReadFile(self.handle, buffer, size, None, ctypes.byref(overlapped))
        count = self._wait(started, overlapped, "ReadFile")
        return buffer.raw[:count] if count > 0 else b""

    def write(self, data: bytes) -> None:
        view = memoryview(data)
        while view:
            buffer = ctypes.create_string_buffer(bytes(view), len(view))
            overlapped = self._overlapped()
            started = self._k32.WriteFile(self.handle, buffer, len(view), None, ctypes.byref(overlapped))
            count = self._wait(started, overlapped, "WriteFile")
            if count <= 0:
                raise BrokenPipeError("the client closed the pipe")
            view = view[count:]

    def cancel(self) -> None:
        """Wake every thread waiting on this handle."""
        if not self._closed:
            self._k32.CancelIoEx(self.handle, None)

    def close(self) -> None:
        if not self._closed:
            self.cancel()
            self._k32.DisconnectNamedPipe(self.handle)
            self._k32.CloseHandle(self.handle)
            self._closed = True


def channel(pipe: PipeHandle) -> Channel:
    return BlockingChannel(pipe.read, pipe.write, pipe.close)


async def serve(name: str, handler: Callable[[Channel], Coroutine[Any, Any, None]], stopping: asyncio.Event,
                sid: str | None = None) -> None:
    """Accept clients until ``stopping`` is set. The first instance is created before the first wait, so a
    name taken by someone else fails here, at start, with an OSError."""
    sddl = security_descriptor(sid or current_user_sid())
    first = True
    running: set[asyncio.Task[None]] = set()
    stop = asyncio.create_task(stopping.wait())
    try:
        while not stopping.is_set():
            try:
                pipe = PipeHandle(name, sddl, first=first)
            except OSError as exc:
                if first or exc.errno != ERROR_PIPE_BUSY:
                    raise
                await asyncio.wait({stop}, timeout=0.5)  # all instances in use: wait for one to close
                continue
            first = False
            accept = asyncio.create_task(asyncio.to_thread(pipe.connect))
            await asyncio.wait({accept, stop}, return_when=asyncio.FIRST_COMPLETED)
            if not accept.done():
                pipe.cancel()
                with contextlib.suppress(Exception):
                    await accept
                pipe.close()
                break
            if not accept.result():
                pipe.close()
                continue
            task = asyncio.create_task(handler(channel(pipe)))
            running.add(task)
            task.add_done_callback(running.discard)
    finally:
        stop.cancel()
        for task in list(running):
            task.cancel()
        await asyncio.gather(*running, return_exceptions=True)
