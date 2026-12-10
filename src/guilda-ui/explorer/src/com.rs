// SPDX-License-Identifier: GPL-3.0-or-later
//! The COM side: the class factory, the command and the two DLL exports Windows calls.

use std::ffi::c_void;
use std::path::PathBuf;

use windows::Win32::Foundation::{
    CLASS_E_CLASSNOTAVAILABLE, CLASS_E_NOAGGREGATION, E_NOTIMPL, E_POINTER, ERROR_FILE_NOT_FOUND,
    HMODULE, S_FALSE, WIN32_ERROR,
};
use windows::Win32::System::Com::{CoTaskMemFree, IBindCtx, IClassFactory, IClassFactory_Impl};
use windows::Win32::System::LibraryLoader::{
    GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS, GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
    GetModuleFileNameW, GetModuleHandleExW,
};
use windows::Win32::UI::Shell::{
    ECF_DEFAULT, ECS_ENABLED, IEnumExplorerCommand, IExplorerCommand, IExplorerCommand_Impl,
    IShellItemArray, SHStrDupW, SIGDN_FILESYSPATH,
};
use windows::core::{
    BOOL, GUID, HRESULT, IUnknown, Interface, PCWSTR, PWSTR, Ref, Result, implement,
};

use crate::{ICON, SHELL_EXE, TITLE, shell_arguments, sibling};

const CLSID_ASK: GUID = GUID::from_u128(0xEBF262F5_8FFE_4004_89BA_B20D81DD5879);

/// The full path of this DLL (the module that contains this function).
fn dll_path() -> Option<PathBuf> {
    let mut module = HMODULE::default();
    let address = dll_path as *const () as *const u16;
    unsafe {
        GetModuleHandleExW(
            GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
            PCWSTR(address),
            &mut module,
        )
        .ok()?;
        let mut buffer = vec![0u16; 32_768];
        let length = GetModuleFileNameW(Some(module), &mut buffer) as usize;
        (length > 0 && length < buffer.len())
            .then(|| PathBuf::from(String::from_utf16_lossy(&buffer[..length])))
    }
}

/// A string Explorer frees with CoTaskMemFree.
fn co_string(text: &str) -> Result<PWSTR> {
    let wide: Vec<u16> = text.encode_utf16().chain(Some(0)).collect();
    unsafe { SHStrDupW(PCWSTR(wide.as_ptr())) }
}

/// The file-system paths of the selected items (items without one, such as Control Panel entries, are
/// skipped).
fn selected_paths(items: &IShellItemArray) -> Result<Vec<String>> {
    let mut paths = Vec::new();
    unsafe {
        let count = items.GetCount()? as usize;
        for i in 0..count.min(crate::MAX_ITEMS) {
            let item = items.GetItemAt(i as u32)?;
            if let Ok(name) = item.GetDisplayName(SIGDN_FILESYSPATH) {
                paths.push(String::from_utf16_lossy(name.as_wide()));
                CoTaskMemFree(Some(name.0 as *const c_void));
            }
        }
    }
    Ok(paths)
}

#[implement(IExplorerCommand)]
struct AskCommand;

impl IExplorerCommand_Impl for AskCommand_Impl {
    fn GetTitle(&self, _items: Ref<IShellItemArray>) -> Result<PWSTR> {
        co_string(TITLE)
    }

    fn GetIcon(&self, _items: Ref<IShellItemArray>) -> Result<PWSTR> {
        let icon = dll_path()
            .map(|dll| sibling(&dll, ICON))
            .ok_or_else(|| windows::core::Error::from(E_NOTIMPL))?;
        co_string(&icon.to_string_lossy())
    }

    fn GetToolTip(&self, _items: Ref<IShellItemArray>) -> Result<PWSTR> {
        Err(E_NOTIMPL.into())
    }

    fn GetCanonicalName(&self) -> Result<GUID> {
        Ok(CLSID_ASK)
    }

    fn GetState(&self, _items: Ref<IShellItemArray>, _ok_to_be_slow: BOOL) -> Result<u32> {
        Ok(ECS_ENABLED.0 as u32)
    }

    fn Invoke(&self, items: Ref<IShellItemArray>, _context: Ref<IBindCtx>) -> Result<()> {
        let items = items.ok()?;
        let paths = selected_paths(items)?;
        if paths.is_empty() {
            return Ok(());
        }
        let shell = dll_path()
            .map(|dll| sibling(&dll, SHELL_EXE))
            .ok_or_else(|| windows::core::Error::from(E_POINTER))?;
        // std quotes every argument for CreateProcess; no shell is involved.
        std::process::Command::new(shell)
            .args(shell_arguments(paths))
            .spawn()
            .map(drop)
            .map_err(|e| {
                let code =
                    WIN32_ERROR(e.raw_os_error().unwrap_or(ERROR_FILE_NOT_FOUND.0 as i32) as u32);
                windows::core::Error::new(code.to_hresult(), "could not start GuildaShell.exe")
            })
    }

    fn GetFlags(&self) -> Result<u32> {
        Ok(ECF_DEFAULT.0 as u32)
    }

    fn EnumSubCommands(&self) -> Result<IEnumExplorerCommand> {
        Err(E_NOTIMPL.into())
    }
}

#[implement(IClassFactory)]
struct Factory;

impl IClassFactory_Impl for Factory_Impl {
    fn CreateInstance(
        &self,
        outer: Ref<IUnknown>,
        iid: *const GUID,
        object: *mut *mut c_void,
    ) -> Result<()> {
        if object.is_null() || iid.is_null() {
            return Err(E_POINTER.into());
        }
        unsafe { *object = std::ptr::null_mut() };
        if outer.is_some() {
            return Err(CLASS_E_NOAGGREGATION.into());
        }
        let command: IExplorerCommand = AskCommand.into();
        unsafe { command.query(iid, object).ok() }
    }

    fn LockServer(&self, _lock: BOOL) -> Result<()> {
        Ok(())
    }
}

/// # Safety
/// Called by COM with valid pointers (checked for null anyway).
#[unsafe(no_mangle)]
pub unsafe extern "system" fn DllGetClassObject(
    clsid: *const GUID,
    iid: *const GUID,
    object: *mut *mut c_void,
) -> HRESULT {
    if clsid.is_null() || iid.is_null() || object.is_null() {
        return E_POINTER;
    }
    unsafe {
        *object = std::ptr::null_mut();
        if *clsid != CLSID_ASK {
            return CLASS_E_CLASSNOTAVAILABLE;
        }
        let factory: IClassFactory = Factory.into();
        factory.query(iid, object)
    }
}

/// The surrogate keeps the DLL loaded for as long as it runs; it is small and holds no state.
#[unsafe(no_mangle)]
pub extern "system" fn DllCanUnloadNow() -> HRESULT {
    S_FALSE
}
