// SPDX-License-Identifier: GPL-3.0-or-later
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Data;

namespace Guilda.Ui.Shell;

/// <summary>true → Visible, anything else → Collapsed, for {Binding} (which does not convert bool itself).</summary>
public sealed partial class BoolToVisibility : IValueConverter
{
    public object Convert(object value, Type targetType, object parameter, string language) =>
        value is true ? Visibility.Visible : Visibility.Collapsed;

    public object ConvertBack(object value, Type targetType, object parameter, string language) =>
        value is Visibility.Visible;
}
