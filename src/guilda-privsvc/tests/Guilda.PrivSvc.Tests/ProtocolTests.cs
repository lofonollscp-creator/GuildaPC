// SPDX-License-Identifier: GPL-3.0-or-later
// Framing and JSON parsing of the pipe protocol.

using System.Buffers.Binary;
using System.Text;
using Guilda.PrivSvc.Core;

namespace Guilda.PrivSvc.Tests;

public sealed class ProtocolTests
{
    private static readonly CancellationToken Ct = TestContext.Current.CancellationToken;

    private static byte[] Frame(int length, byte[]? body = null)
    {
        var header = new byte[4];
        BinaryPrimitives.WriteInt32LittleEndian(header, length);
        return [.. header, .. body ?? []];
    }

    [Fact]
    public async Task A_frame_round_trips()
    {
        using var stream = new MemoryStream();
        var body = Protocol.Serialize(new Request(1, "a", RequestAction.Ping));
        await Protocol.WriteFrameAsync(stream, body, Ct);
        stream.Position = 0;
        Assert.Equal(body, await Protocol.ReadFrameAsync(stream, Ct));
        Assert.Null(await Protocol.ReadFrameAsync(stream, Ct)); // closed after one message
    }

    [Fact]
    public async Task A_frame_split_over_many_reads_is_reassembled()
    {
        var body = Encoding.UTF8.GetBytes("{\"v\":1}");
        using var stream = new TrickleStream(Frame(body.Length, body));
        Assert.Equal(body, await Protocol.ReadFrameAsync(stream, Ct));
    }

    [Theory]
    [InlineData(0)]
    [InlineData(-1)]
    [InlineData(Protocol.MaxMessageBytes + 1)]
    [InlineData(int.MaxValue)]
    public async Task Lengths_outside_the_limit_are_refused_before_reading(int length)
    {
        using var stream = new MemoryStream(Frame(length));
        var ex = await Assert.ThrowsAsync<PrivSvcException>(() => Protocol.ReadFrameAsync(stream, Ct));
        Assert.Equal(ErrorCode.InvalidRequest, ex.Code);
    }

    [Fact]
    public async Task Truncated_frames_are_refused()
    {
        using var shortBody = new MemoryStream(Frame(10, [1, 2, 3]));
        await Assert.ThrowsAsync<PrivSvcException>(() => Protocol.ReadFrameAsync(shortBody, Ct));
        using var noBody = new MemoryStream(Frame(10));
        await Assert.ThrowsAsync<PrivSvcException>(() => Protocol.ReadFrameAsync(noBody, Ct));
        using var shortHeader = new MemoryStream([1, 0]);
        await Assert.ThrowsAsync<PrivSvcException>(() => Protocol.ReadFrameAsync(shortHeader, Ct));
    }

    [Fact]
    public async Task Writing_checks_its_arguments_and_the_limit()
    {
        using var stream = new MemoryStream();
        await Assert.ThrowsAsync<ArgumentNullException>(() => Protocol.WriteFrameAsync(null!, [], Ct));
        await Assert.ThrowsAsync<ArgumentNullException>(() => Protocol.WriteFrameAsync(stream, null!, Ct));
        await Assert.ThrowsAsync<ArgumentNullException>(() => Protocol.ReadFrameAsync(null!, Ct));
        var ex = await Assert.ThrowsAsync<PrivSvcException>(() => Protocol.WriteFrameAsync(stream, new byte[Protocol.MaxMessageBytes + 1], Ct));
        Assert.Equal(ErrorCode.Failed, ex.Code);
    }

    [Fact]
    public void A_full_request_parses_with_snake_case_names()
    {
        var json = """
            {"v":1,"id":"7","action":"apply","plan_hash":"ab","origin":"chat",
             "operation":{"kind":"registry.set","path":"HKLM\\SOFTWARE\\Policies\\X","value_name":"A",
                          "value_type":"multi_string","lines":["a","b"]}}
            """;
        var r = Protocol.ParseRequest(Encoding.UTF8.GetBytes(json));
        Assert.Equal(RequestAction.Apply, r.Action);
        Assert.Equal(RegistryValueKind.MultiString, r.Operation!.ValueType);
        Assert.Equal(["a", "b"], r.Operation.Lines!);
        Assert.Equal("ab", r.PlanHash);
    }

    [Theory]
    [InlineData("""{"v":1,"id":"1","action":"ping","admin":true}""")]                      // unknown member
    [InlineData("""{"v":1,"id":"1","action":1}""")]                                         // integer enum
    [InlineData("""{"v":1,"id":"1","action":"sudo"}""")]                                     // not a known name
    [InlineData("""{"v":1,"id":"1","action":"1"}""")]                                        // number in a string
    [InlineData("""{"v":2,"id":"1","action":"ping"}""")]                                    // other version
    [InlineData("""{"id":"1","action":"ping"}""")]                                          // version 0
    [InlineData("""{"v":1,"id":"1","action":"plan","operation":{"kind":"x","sudo":1}}""")]  // nested unknown member
    [InlineData("""{"v":1,"id":"1","action":"plan","operation":{"kind":"x","start_type":3}}""")]
    [InlineData("null")]
    [InlineData("[]")]
    [InlineData("{")]
    [InlineData("")]
    [InlineData("""{"v":1,"id":"1","action":"ping","origin":{"a":{"b":{"c":{"d":{"e":{"f":{"g":{}}}}}}}}}""")] // depth
    public void Bad_requests_are_invalid(string json)
    {
        var ex = Assert.Throws<PrivSvcException>(() => Protocol.ParseRequest(Encoding.UTF8.GetBytes(json)));
        Assert.Equal(ErrorCode.InvalidRequest, ex.Code);
    }

    [Fact]
    public void Responses_omit_nulls_and_use_names_for_enums()
    {
        var text = Encoding.UTF8.GetString(Protocol.Serialize(new Response(1, "x", false, ErrorCode.InvalidArgument, "m")));
        Assert.Equal("""{"v":1,"id":"x","ok":false,"error":"invalid_argument","message":"m"}""", text);
    }

    [Fact]
    public void Exception_constructors_default_to_failed()
    {
        Assert.Equal(ErrorCode.Failed, new PrivSvcException().Code);
        Assert.Equal(ErrorCode.Failed, new PrivSvcException("m").Code);
        var inner = new InvalidOperationException();
        var ex = new PrivSvcException("m", inner);
        Assert.Same(inner, ex.InnerException);
        Assert.Equal(ErrorCode.Failed, ex.Code);
    }

    /// <summary>Returns at most one byte per read, like a slow pipe.</summary>
    private sealed class TrickleStream(byte[] data) : MemoryStream(data)
    {
        public override ValueTask<int> ReadAsync(Memory<byte> buffer, CancellationToken cancellationToken = default) =>
            base.ReadAsync(buffer[..Math.Min(1, buffer.Length)], cancellationToken);
    }
}
