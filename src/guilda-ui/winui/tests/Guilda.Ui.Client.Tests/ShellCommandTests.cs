// SPDX-License-Identifier: GPL-3.0-or-later
using System.Text;

namespace Guilda.Ui.Client.Tests;

public sealed class ShellCommandTests
{
    [Fact]
    public void Ask_takes_every_argument_after_the_flag()
    {
        var args = ShellArgs.Parse(["--background", "--ask", @"C:\a.txt", "--background", @"D:\Docs"]);
        Assert.True(args.Background);
        Assert.Equal([@"C:\a.txt", "--background", @"D:\Docs"], args.Ask);
    }

    [Fact]
    public void Plain_start_asks_nothing()
    {
        var args = ShellArgs.Parse([]);
        Assert.False(args.Background);
        Assert.Empty(args.Ask);
        Assert.True(ShellArgs.Parse(["--BACKGROUND"]).Background);
    }

    [Fact]
    public void Ask_message_round_trips_absolute_paths_only()
    {
        var data = AskMessage.Encode([@"C:\Users\a\note.txt", "relative.txt", @"\\server\share\b.png", "/home/a"]);
        Assert.Equal([@"C:\Users\a\note.txt", @"\\server\share\b.png", "/home/a"], AskMessage.Decode(data));
    }

    [Fact]
    public void Ask_message_keeps_at_most_the_limit()
    {
        var many = Enumerable.Range(0, AskMessage.MaxPaths + 5).Select(i => $@"C:\f{i}.txt");
        Assert.Equal(AskMessage.MaxPaths, AskMessage.Decode(AskMessage.Encode(many)).Count);
    }

    [Fact]
    public void Malformed_ask_messages_are_dropped()
    {
        Assert.Empty(AskMessage.Decode([]));
        Assert.Empty(AskMessage.Decode([0x41])); // odd length: not UTF-16
        Assert.Empty(AskMessage.Decode(Encoding.Unicode.GetBytes(@"C:\a.txt" + "\0relative")));
        Assert.Empty(AskMessage.Decode(Encoding.Unicode.GetBytes(@"C:\a.txt" + "\0\0")));
        var tooMany = string.Join('\0', Enumerable.Range(0, AskMessage.MaxPaths + 1).Select(i => $"/f{i}"));
        Assert.Empty(AskMessage.Decode(Encoding.Unicode.GetBytes(tooMany)));
        Assert.Empty(AskMessage.Decode(new byte[AskMessage.MaxBytes + 2]));
    }

    [Theory]
    [InlineData("tauri", true, "tauri")]
    [InlineData("tauri", false, "winui")]
    [InlineData("winui", true, "winui")]
    [InlineData(null, true, "winui")]
    public void Frontend_falls_back_to_winui(string? configured, bool installed, string expected) =>
        Assert.Equal(expected, Frontend.Choose(configured, installed));
}
