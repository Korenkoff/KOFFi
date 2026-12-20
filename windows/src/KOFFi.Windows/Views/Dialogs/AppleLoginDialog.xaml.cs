using System.Windows;
using System.Windows.Input;
using KOFFi.Core.Models;
using KOFFi.Core.State;
using Wpf.Ui.Appearance;
using Wpf.Ui.Controls;

namespace KOFFi.Windows.Views.Dialogs;

public partial class AppleLoginDialog : FluentWindow
{
    private static readonly string[] Regions = ["RU", "US", "IN", "TR", "KZ", "BY", "GB"];

    private readonly AppState _state;
    private CancellationTokenSource? _loginCts;
    private bool _needs2Fa;
    private bool _isSubmitting;

    public AppleLoginDialog(AppState state, AppleAccountProfile? prefill = null)
    {
        InitializeComponent();
        _state = state;

        foreach (var r in Regions) RegionCombo.Items.Add(r);
        RegionCombo.SelectedItem = prefill is not null && Regions.Contains(prefill.Region) ? prefill.Region : "RU";

        if (prefill is not null)
        {
            LabelBox.Text = prefill.Label;
            EmailBox.Text = prefill.Email;
        }

        Loaded += (_, _) =>
        {
            if (!string.IsNullOrWhiteSpace(EmailBox.Text))
                PasswordBox.Focus();
            else
                EmailBox.Focus();
        };

        Closing += (_, _) =>
        {
            _loginCts?.Cancel();
            PasswordBox.Password = "";
            CodeBox.Text = "";
        };
    }

    private void Input_KeyDown(object sender, KeyEventArgs e)
    {
        if (e.Key == Key.Enter) Submit();
    }

    private void CancelOrBackBtn_Click(object sender, RoutedEventArgs e)
    {
        if (_needs2Fa)
        {
            _loginCts?.Cancel();
            _needs2Fa = false;
            CodeBox.Text = "";
            ErrorText.Visibility = Visibility.Collapsed;
            UpdateStepUI();
        }
        else
        {
            _loginCts?.Cancel();
            Close();
        }
    }

    private void SubmitBtn_Click(object sender, RoutedEventArgs e) => Submit();

    private async void Submit()
    {
        var email = (EmailBox.Text ?? "").Trim();
        var password = PasswordBox.Password ?? "";
        var code = (CodeBox.Text ?? "").Trim();
        var label = (LabelBox.Text ?? "").Trim();
        var region = RegionCombo.SelectedItem?.ToString() ?? "RU";

        if (string.IsNullOrEmpty(email) || string.IsNullOrEmpty(password) || (_needs2Fa && string.IsNullOrEmpty(code)) || _isSubmitting)
            return;

        _isSubmitting = true;
        ErrorText.Visibility = Visibility.Collapsed;
        BusyRing.Visibility = Visibility.Visible;
        SubmitBtn.IsEnabled = false;

        _loginCts?.Cancel();
        _loginCts = new CancellationTokenSource();

        try
        {
            var outcome = await _state.AddAndLoginAccountAsync(label, email, password, region, code, _loginCts.Token);
            if (_loginCts.IsCancellationRequested) return;

            switch (outcome.Kind)
            {
                case LoginOutcomeKind.Success:
                    PasswordBox.Password = "";
                    CodeBox.Text = "";
                    DialogResult = true;
                    Close();
                    break;
                case LoginOutcomeKind.NeedsTwoFactor:
                    _needs2Fa = true;
                    UpdateStepUI();
                    CodeBox.Focus();
                    break;
                case LoginOutcomeKind.Failed:
                    ErrorText.Text = outcome.ErrorMessage ?? "Ошибка входа.";
                    ErrorText.Visibility = Visibility.Visible;
                    break;
            }
        }
        catch (Exception ex)
        {
            ErrorText.Text = $"Ошибка входа: {ex.Message}";
            ErrorText.Visibility = Visibility.Visible;
        }
        finally
        {
            _isSubmitting = false;
            BusyRing.Visibility = Visibility.Collapsed;
            SubmitBtn.IsEnabled = true;
        }
    }

    private void UpdateStepUI()
    {
        HeaderTitle.Text = _needs2Fa ? "Подтверждение входа" : "Вход в Apple Account";
        HeaderSubtitle.Text = _needs2Fa
            ? "На ваш iPhone отправлен 6-значный код."
            : "Пароль используется только для входа и не сохраняется в дампы.";
        CredentialsPanel.Visibility = _needs2Fa ? Visibility.Collapsed : Visibility.Visible;
        TwoFactorPanel.Visibility = _needs2Fa ? Visibility.Visible : Visibility.Collapsed;
        CancelOrBackBtn.Content = _needs2Fa ? "Назад" : "Отмена";
        SubmitBtn.Content = _needs2Fa ? "Подтвердить" : "Продолжить";
    }
}
