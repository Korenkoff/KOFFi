using System.Windows;
using Wpf.Ui.Controls;

namespace KOFFi.Windows.Views.Dialogs;

public partial class SafetyGuideDialog : FluentWindow
{
    public SafetyGuideDialog()
    {
        InitializeComponent();
    }

    private void Ok_Click(object sender, RoutedEventArgs e) => Close();
}
