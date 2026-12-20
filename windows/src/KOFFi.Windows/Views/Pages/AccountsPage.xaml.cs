using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using KOFFi.Core.Models;
using KOFFi.Core.State;
using KOFFi.Windows.Services;
using KOFFi.Windows.Views.Dialogs;
using Wpf.Ui.Controls;
using TextBlock = System.Windows.Controls.TextBlock;

namespace KOFFi.Windows.Views.Pages;

public partial class AccountsPage : UserControl
{
    private readonly AppState _state;

    public AccountsPage(AppState state)
    {
        InitializeComponent();
        _state = state;

        _state.AccountsChanged += RefreshUI;
        _state.OwnershipChanged += RefreshUI;
        RefreshUI();
    }

    private void RefreshUI()
    {
        CountText.Text = $" · {_state.Accounts.Count}";
        AccountsPanel.Children.Clear();

        if (_state.Accounts.Count == 0)
        {
            EmptyCard.Visibility = Visibility.Visible;
            return;
        }
        EmptyCard.Visibility = Visibility.Collapsed;

        var successBrush = (Brush)FindResource("KoffiSuccessBrush");
        var successBg = (Brush)FindResource("KoffiSuccessBgBrush");
        var warningBrush = (Brush)FindResource("KoffiWarningBrush");
        var warningBg = (Brush)FindResource("KoffiWarningBgBrush");
        var secondaryBrush = (Brush)FindResource("TextFillColorSecondaryBrush");
        var subtleBg = (Brush)FindResource("SubtleFillColorSecondaryBrush");

        foreach (var acc in _state.Accounts)
        {
            bool isActive = acc.Id == _state.ActiveAccountId;
            int libCount = _state.LibraryCount(acc);

            var grid = new Grid();
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            var avatar = new Border
            {
                Width = 40,
                Height = 40,
                CornerRadius = new CornerRadius(20),
                Background = acc.HasStoredToken ? subtleBg : warningBg,
                Margin = new Thickness(0, 0, 12, 0),
                Child = new SymbolIcon
                {
                    Symbol = acc.HasStoredToken ? SymbolRegular.Person24 : SymbolRegular.LockClosed24,
                    Foreground = acc.HasStoredToken ? (Brush)FindResource("TextFillColorPrimaryBrush") : warningBrush,
                    FontSize = 18,
                    HorizontalAlignment = HorizontalAlignment.Center,
                    VerticalAlignment = VerticalAlignment.Center
                }
            };
            Grid.SetColumn(avatar, 0);

            var info = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
            var labelRow = new StackPanel { Orientation = Orientation.Horizontal };
            labelRow.Children.Add(new TextBlock { Text = acc.Label, FontSize = 14, FontWeight = FontWeights.SemiBold, VerticalAlignment = VerticalAlignment.Center });
            var regionCapsule = new Border
            {
                Margin = new Thickness(7, 0, 0, 0),
                Padding = new Thickness(7, 1, 7, 1),
                Child = new TextBlock { Text = acc.Region, FontSize = 10.5, FontWeight = FontWeights.SemiBold }
            };
            regionCapsule.SetResourceReference(FrameworkElement.StyleProperty, "KoffiCapsuleStyle");
            labelRow.Children.Add(regionCapsule);
            info.Children.Add(labelRow);
            info.Children.Add(new TextBlock
            {
                Text = acc.HasStoredToken ? $"{acc.Email} • В библиотеке: {libCount}" : $"{acc.Email} • Нужен повторный вход",
                FontSize = 12,
                Foreground = acc.HasStoredToken ? secondaryBrush : warningBrush,
                TextTrimming = TextTrimming.CharacterEllipsis,
                Margin = new Thickness(0, 2, 0, 0)
            });
            Grid.SetColumn(info, 1);

            var actions = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(10, 0, 0, 0) };
            if (acc.HasStoredToken)
            {
                var libBtn = new Wpf.Ui.Controls.Button
                {
                    Content = "Библиотека",
                    Icon = new SymbolIcon(SymbolRegular.Library20),
                    Padding = new Thickness(11, 5, 11, 5),
                    FontSize = 12,
                    Margin = new Thickness(0, 0, 6, 0)
                };
                libBtn.SetResourceReference(FrameworkElement.StyleProperty, "KoffiSecondaryButton");
                libBtn.Click += (_, _) =>
                {
                    var dlg = new AccountLibraryDialog(_state, acc);
                    DialogHelper.ShowModal(Window.GetWindow(this), dlg);
                };
                actions.Children.Add(libBtn);
            }

            if (!acc.HasStoredToken)
            {
                var reloginBtn = new Wpf.Ui.Controls.Button
                {
                    Content = "Войти",
                    Padding = new Thickness(12, 5, 12, 5),
                    FontSize = 12,
                    Margin = new Thickness(0, 0, 6, 0)
                };
                reloginBtn.SetResourceReference(FrameworkElement.StyleProperty, "KoffiPrimaryButton");
                reloginBtn.Click += (_, _) => _state.RequestOpenLogin(acc);
                actions.Children.Add(reloginBtn);
            }
            else if (isActive)
            {
                actions.Children.Add(new Border
                {
                    CornerRadius = new CornerRadius(6),
                    Padding = new Thickness(10, 4, 10, 4),
                    Background = successBg,
                    Margin = new Thickness(0, 0, 6, 0),
                    VerticalAlignment = VerticalAlignment.Center,
                    Child = new TextBlock { Text = "Активен", FontSize = 12, FontWeight = FontWeights.SemiBold, Foreground = successBrush }
                });
            }
            else
            {
                var selectBtn = new Wpf.Ui.Controls.Button
                {
                    Content = "Выбрать",
                    Padding = new Thickness(12, 5, 12, 5),
                    FontSize = 12,
                    FontWeight = FontWeights.SemiBold,
                    Margin = new Thickness(0, 0, 6, 0)
                };
                selectBtn.SetResourceReference(FrameworkElement.StyleProperty, "KoffiSecondaryButton");
                selectBtn.Click += (_, _) => _state.SwitchAccount(acc);
                actions.Children.Add(selectBtn);
            }

            var delBtn = new Wpf.Ui.Controls.Button
            {
                Icon = new SymbolIcon(SymbolRegular.Delete20),
                Padding = new Thickness(7, 5, 7, 5),
                ToolTip = "Удалить аккаунт"
            };
            delBtn.SetResourceReference(FrameworkElement.StyleProperty, "KoffiSecondaryButton");
            delBtn.Click += (_, _) => ConfirmAndDelete(acc);
            actions.Children.Add(delBtn);

            Grid.SetColumn(actions, 2);

            grid.Children.Add(avatar);
            grid.Children.Add(info);
            grid.Children.Add(actions);

            var rowBorder = new Border { Child = grid, Margin = new Thickness(0, 0, 0, 8) };
            rowBorder.SetResourceReference(FrameworkElement.StyleProperty, "KoffiListRowStyle");
            AccountsPanel.Children.Add(rowBorder);
        }
    }

    private void ConfirmAndDelete(AppleAccountProfile acc)
    {
        var res = System.Windows.MessageBox.Show(
            $"Сохранённый токен и веб-профиль для «{acc.Label}» ({acc.Email}) будут удалены с этого ПК.",
            "Удалить аккаунт?",
            System.Windows.MessageBoxButton.OKCancel,
            System.Windows.MessageBoxImage.Warning);
        if (res == System.Windows.MessageBoxResult.OK)
        {
            _state.RemoveAccount(acc);
        }
    }

    private void AddAccount_Click(object sender, RoutedEventArgs e) => _state.RequestOpenLogin(null);
    private void SafetyGuide_Click(object sender, RoutedEventArgs e) => _state.RequestSafetyGuide();
}
