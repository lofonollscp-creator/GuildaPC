// SPDX-License-Identifier: GPL-3.0-or-later
using Guilda.Ui.Client;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace Guilda.Ui.Shell;

/// <summary>Picks how each chat item is drawn.</summary>
public sealed partial class ChatTemplateSelector : DataTemplateSelector
{
    public DataTemplate? User { get; set; }
    public DataTemplate? Assistant { get; set; }
    public DataTemplate? Tool { get; set; }
    public DataTemplate? Approval { get; set; }
    public DataTemplate? Notice { get; set; }

    protected override DataTemplate? SelectTemplateCore(object item) => item switch
    {
        UserMessage => User,
        AssistantMessage => Assistant,
        ToolCall => Tool,
        ApprovalPrompt => Approval,
        _ => Notice,
    };

    protected override DataTemplate? SelectTemplateCore(object item, DependencyObject container) =>
        SelectTemplateCore(item);
}
