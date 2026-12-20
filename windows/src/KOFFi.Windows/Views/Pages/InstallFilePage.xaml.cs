using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using KOFFi.Core.Models;
using KOFFi.Core.Services;
using KOFFi.Core.State;
using KOFFi.Windows.Services;
using Wpf.Ui.Controls;
using TextBlock = System.Windows.Controls.TextBlock;

namespace KOFFi.Windows.Views.Pages;

public partial class InstallFilePage : UserControl
{
    private readonly AppState _state;
    private InspectedIpaInfo? _inspected;
    private InstallMode _mode = InstallMode.AppStoreRestore;
    private int _loadGen;

    public InstallFilePage(AppState state)
    {
        InitializeComponent();
        _state = state;

        _state.PropertyChanged += (_, e) =>
        {
            if (e.PropertyName == nameof(AppState.PendingInstallFilePath)) ConsumeIncomingPath();
            else if (e.PropertyName == nameof(AppState.PendingResignRequest)) ConsumePendingResign();
            else if (e.PropertyName == nameof(AppState.SideloadCliPath)) UpdateModePanels();
        };
        _state.SignedRecordsChanged += RebuildSignedHistory;

        Loaded += (_, _) =>
        {
            ConsumeIncomingPath();
            ConsumePendingResign();
            RebuildModeCards();
            RebuildSignedHistory();
        };

        RebuildModeCards();
        UpdateModePanels();
        RebuildSignedHistory();
    }

    private void ConsumeIncomingPath()
    {
        var path = _state.PendingInstallFilePath;
        if (string.IsNullOrEmpty(path)) return;
        _state.PendingInstallFilePath = null;
        _ = LoadIpaAsync(path, forcedMode: null);
    }

    private void ConsumePendingResign()
    {
        var req = _state.PendingResignRequest;
        if (req is null) return;
        _state.PendingResignRequest = null;

        AppleEmailBox.Text = req.AccountEmail;
        ApplePasswordBox.Password = "";
        Apple2FaBox.Text = "";
        _ = LoadIpaAsync(req.IpaPath, req.IsPaidDev ? InstallMode.PaidDeveloper : InstallMode.FreeAppleID);
        Dispatcher.BeginInvoke(() => ApplePasswordBox.Focus());
    }

    private async Task LoadIpaAsync(string path, InstallMode? forcedMode)
    {
        var myGen = ++_loadGen;
        InspectRing.Visibility = Visibility.Visible;
        DropIconBadge.Visibility = Visibility.Collapsed;
        DropTitle.Text = "Анализируем .ipa…";
        DropSubtitle.Text = "Читаем Info.plist и проверяем подпись FairPlay";

        try
        {
            var info = await IpaInspector.InspectAsync(path, checkDrm: true);
            if (_loadGen != myGen) return;

            InspectRing.Visibility = Visibility.Collapsed;
            DropIconBadge.Visibility = Visibility.Visible;

            if (!info.IsValidIpa)
            {
                _inspected = null;
                DropIconBadge.Background = (Brush)FindResource("KoffiDangerBgBrush");
                DropIcon.Symbol = SymbolRegular.Warning24;
                DropIcon.Foreground = (Brush)FindResource("KoffiDangerBrush");
                DropZoneDashedRect.StrokeDashArray = [5, 4];
                DropZoneDashedRect.Stroke = (Brush)FindResource("KoffiDangerBrush");
                DropTitle.Text = "Некорректный или повреждённый .ipa";
                DropSubtitle.Text = "В архиве не найден Payload/*.app/Info.plist — выберите другой файл";
                UpdateButtonsState();
                return;
            }

            _inspected = info;
            DropIconBadge.Background = (Brush)FindResource("KoffiSuccessBgBrush");
            DropIcon.Symbol = SymbolRegular.CheckmarkCircle24;
            DropIcon.Foreground = (Brush)FindResource("KoffiSuccessBrush");
            DropZoneDashedRect.StrokeDashArray = null;
            DropZoneDashedRect.Stroke = (Brush)FindResource("KoffiSuccessBrush");

            DropTitle.Text = info.Name;
            var ver = string.IsNullOrEmpty(info.Version) ? "—" : info.Version;
            var size = ByteSizeFormatter.FormatFileSize(info.FileSizeBytes);
            var sizePart = string.IsNullOrEmpty(size) ? "" : $" • {size}";
            DropSubtitle.Text = info.IsFairPlayEncrypted
                ? $"Оригинальный файл из App Store • v{ver}{sizePart}"
                : $"Расшифрованный файл • v{ver}{sizePart} • Нужна подпись";

            _mode = forcedMode ?? (info.IsFairPlayEncrypted ? InstallMode.AppStoreRestore : InstallMode.FreeAppleID);
            RebuildModeCards();
            UpdateModePanels();
        }
        catch (Exception ex)
        {
            if (_loadGen != myGen) return;
            _inspected = null;
            InspectRing.Visibility = Visibility.Collapsed;
            DropIconBadge.Visibility = Visibility.Visible;
            DropIconBadge.Background = (Brush)FindResource("KoffiDangerBgBrush");
            DropIcon.Symbol = SymbolRegular.Warning24;
            DropIcon.Foreground = (Brush)FindResource("KoffiDangerBrush");
            DropZoneDashedRect.StrokeDashArray = [5, 4];
            DropZoneDashedRect.Stroke = (Brush)FindResource("KoffiDangerBrush");
            DropTitle.Text = "Не удалось прочитать файл";
            DropSubtitle.Text = ex.Message;
            UpdateButtonsState();
        }
    }

    private void RebuildModeCards()
    {
        ModesGrid.Children.Clear();
        var accentBrush = (Brush)FindResource("KoffiAccentBrush");
        var primaryBrush = (Brush)FindResource("KoffiPrimaryButtonBg");
        var accentBg = (Brush)FindResource("KoffiAccentBgBrush");
        var cardBg = (Brush)FindResource("CardBackgroundFillColorDefaultBrush");
        var cardStroke = (Brush)FindResource("CardStrokeColorDefaultBrush");
        var secondaryBrush = (Brush)FindResource("TextFillColorSecondaryBrush");

        var modes = Enum.GetValues<InstallMode>();
        (int Row, int Col)[] positions = [(0, 0), (0, 2), (2, 0), (2, 2)];

        for (int i = 0; i < modes.Length; i++)
        {
            var m = modes[i];
            bool selected = m == _mode;
            var iconSym = m switch
            {
                InstallMode.AppStoreRestore => SymbolRegular.CheckmarkStarburst24,
                InstallMode.FreeAppleID => SymbolRegular.Clock24,
                InstallMode.CertificateP12 => SymbolRegular.Key24,
                InstallMode.PaidDeveloper => SymbolRegular.Star24,
                _ => SymbolRegular.Apps24
            };

            var grid = new Grid();
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            var leftIconTile = new Border
            {
                Width = 36,
                Height = 36,
                CornerRadius = new CornerRadius(10),
                Background = selected ? accentBg : (Brush)FindResource("SubtleFillColorSecondaryBrush"),
                Margin = new Thickness(0, 0, 12, 0),
                VerticalAlignment = VerticalAlignment.Center,
                Child = new SymbolIcon
                {
                    Symbol = iconSym,
                    FontSize = 19,
                    Foreground = selected ? accentBrush : secondaryBrush,
                    HorizontalAlignment = HorizontalAlignment.Center,
                    VerticalAlignment = VerticalAlignment.Center
                }
            };
            Grid.SetColumn(leftIconTile, 0);

            var textStack = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
            textStack.Children.Add(new TextBlock { Text = m.GetTitle(), FontSize = 13.5, FontWeight = FontWeights.SemiBold });
            textStack.Children.Add(new TextBlock { Text = m.GetSubtitle(), FontSize = 11.5, Foreground = secondaryBrush, TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 1, 0, 0) });
            Grid.SetColumn(textStack, 1);

            var checkIcon = new SymbolIcon
            {
                Symbol = selected ? SymbolRegular.CheckmarkCircle24 : SymbolRegular.Circle24,
                FontSize = 18,
                Foreground = selected ? accentBrush : secondaryBrush,
                Margin = new Thickness(8, 0, 0, 0),
                VerticalAlignment = VerticalAlignment.Center
            };
            Grid.SetColumn(checkIcon, 2);

            grid.Children.Add(leftIconTile);
            grid.Children.Add(textStack);
            grid.Children.Add(checkIcon);

            var border = new Border
            {
                Child = grid,
                Padding = new Thickness(14, 12, 14, 12),
                CornerRadius = new CornerRadius(11),
                Background = selected ? accentBg : cardBg,
                BorderBrush = selected ? primaryBrush : cardStroke,
                BorderThickness = new Thickness(selected ? 1.4 : 1.0),
                Cursor = System.Windows.Input.Cursors.Hand
            };
            border.MouseLeftButtonUp += (_, _) =>
            {
                _mode = m;
                RebuildModeCards();
                UpdateModePanels();
            };

            Grid.SetRow(border, positions[i].Row);
            Grid.SetColumn(border, positions[i].Col);
            ModesGrid.Children.Add(border);
        }
    }

    private void UpdateModePanels()
    {
        PanelAppStore.Visibility = _mode == InstallMode.AppStoreRestore ? Visibility.Visible : Visibility.Collapsed;
        PanelP12.Visibility = _mode == InstallMode.CertificateP12 ? Visibility.Visible : Visibility.Collapsed;
        PanelAppleId.Visibility = _mode is InstallMode.FreeAppleID or InstallMode.PaidDeveloper ? Visibility.Visible : Visibility.Collapsed;

        bool isPaid = _mode == InstallMode.PaidDeveloper;
        AppleSignCardTitle.Text = isPaid ? "Подпись через аккаунт разработчика" : "Бесплатная подпись на 7 дней";
        AppleDurationHint.Text = isPaid ? "Действует 1 год без лимита приложений." : "Через 7 дней приложение нужно будет обновить.";

        bool hasSideloadCli = !string.IsNullOrEmpty(_state.SideloadCliPath);
        MissingSideloadBanner.Visibility = !hasSideloadCli ? Visibility.Visible : Visibility.Collapsed;
        FreeAppleIdHint.Visibility = hasSideloadCli && !isPaid ? Visibility.Visible : Visibility.Collapsed;

        UpdateButtonsState();
    }

    private void UpdateButtonsState()
    {
        bool hasIpa = _inspected is not null;
        DirectInstallBtn.IsEnabled = hasIpa;
        SignP12Btn.IsEnabled = hasIpa
            && !string.IsNullOrWhiteSpace(P12PathBox.Text)
            && !string.IsNullOrWhiteSpace(ProvisionPathBox.Text);
        SignAppleIdBtn.IsEnabled = hasIpa
            && !string.IsNullOrWhiteSpace(AppleEmailBox.Text)
            && !string.IsNullOrEmpty(ApplePasswordBox.Password)
            && !string.IsNullOrEmpty(_state.SideloadCliPath);
    }

    private void RebuildSignedHistory()
    {
        SignedHistoryPanel.Children.Clear();
        if (_state.SignedRecords.Count == 0)
        {
            SignedHistorySection.Visibility = Visibility.Collapsed;
            return;
        }

        SignedHistorySection.Visibility = Visibility.Visible;
        var warningBrush = (Brush)FindResource("KoffiWarningBrush");
        var warningBg = (Brush)FindResource("KoffiWarningBgBrush");
        var secondaryBrush = (Brush)FindResource("TextFillColorSecondaryBrush");
        var tertiaryBrush = (Brush)FindResource("TextFillColorTertiaryBrush");

        foreach (var rec in _state.SignedRecords)
        {
            var grid = new Grid();
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            var info = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
            info.Children.Add(new TextBlock { Text = rec.AppName, FontSize = 14, FontWeight = FontWeights.SemiBold });
            info.Children.Add(new TextBlock
            {
                Text = rec.StatusSubtitle,
                FontSize = 12,
                Foreground = rec.IsExpiringSoon ? warningBrush : secondaryBrush
            });
            Grid.SetColumn(info, 0);

            var right = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
            right.Children.Add(new Border
            {
                CornerRadius = new CornerRadius(6),
                Padding = new Thickness(9, 3, 9, 3),
                Margin = new Thickness(0, 0, 8, 0),
                Background = rec.IsExpiringSoon ? warningBg : (Brush)FindResource("SubtleFillColorSecondaryBrush"),
                Child = new TextBlock
                {
                    Text = rec.DurationBadge,
                    FontSize = 11.5,
                    FontWeight = FontWeights.SemiBold,
                    Foreground = rec.IsExpiringSoon ? warningBrush : (Brush)FindResource("TextFillColorPrimaryBrush")
                }
            });

            if (rec.FileExists)
            {
                var resignBtn = new Wpf.Ui.Controls.Button
                {
                    Content = "Переподписать",
                    Icon = new SymbolIcon(SymbolRegular.ArrowSync20),
                    Padding = new Thickness(10, 5, 10, 5),
                    FontSize = 12,
                    Margin = new Thickness(0, 0, 6, 0)
                };
                resignBtn.SetResourceReference(FrameworkElement.StyleProperty, rec.IsExpiringSoon ? "KoffiPrimaryButton" : "KoffiSecondaryButton");
                resignBtn.Click += (_, _) => _state.RequestResign(rec);
                right.Children.Add(resignBtn);
            }
            else
            {
                right.Children.Add(new TextBlock
                {
                    Text = "Файл перемещён",
                    FontSize = 11.5,
                    Foreground = tertiaryBrush,
                    VerticalAlignment = VerticalAlignment.Center,
                    Margin = new Thickness(0, 0, 8, 0),
                    ToolTip = "Исходный .ipa файл больше не найден по сохранённому пути"
                });
            }

            var delBtn = new Wpf.Ui.Controls.Button
            {
                Icon = new SymbolIcon(SymbolRegular.Delete20),
                Padding = new Thickness(7, 5, 7, 5),
                ToolTip = "Удалить запись"
            };
            delBtn.SetResourceReference(FrameworkElement.StyleProperty, "KoffiSecondaryButton");
            delBtn.Click += (_, _) => _state.RemoveSignedRecord(rec);
            right.Children.Add(delBtn);

            Grid.SetColumn(right, 1);
            grid.Children.Add(info);
            grid.Children.Add(right);

            var histCard = new Border
            {
                Padding = new Thickness(14, 12, 14, 12),
                Margin = new Thickness(0, 0, 0, 8),
                Child = grid
            };
            histCard.SetResourceReference(FrameworkElement.StyleProperty, "KoffiCardStyle");
            SignedHistoryPanel.Children.Add(histCard);
        }
    }

    private void PickIpaFile()
    {
        var path = FileDialogHelper.PickFile("Выберите файл .ipa", "iOS App Package (*.ipa)|*.ipa");
        if (!string.IsNullOrEmpty(path)) _ = LoadIpaAsync(path, forcedMode: null);
    }

    private void PickIpa_Click(object sender, System.Windows.Input.MouseButtonEventArgs e) => PickIpaFile();
    private void PickIpaButton_Click(object sender, RoutedEventArgs e) => PickIpaFile();

    private void PickP12_Click(object sender, RoutedEventArgs e)
    {
        var p = FileDialogHelper.PickFile("Выберите сертификат .p12", "PKCS#12 Certificate (*.p12)|*.p12");
        if (!string.IsNullOrEmpty(p)) P12PathBox.Text = p;
    }

    private void PickProvision_Click(object sender, RoutedEventArgs e)
    {
        var p = FileDialogHelper.PickFile("Выберите профиль .mobileprovision", "Provisioning Profile (*.mobileprovision)|*.mobileprovision");
        if (!string.IsNullOrEmpty(p)) ProvisionPathBox.Text = p;
    }

    private void PickDylib_Click(object sender, RoutedEventArgs e)
    {
        var p = FileDialogHelper.PickFile("Выберите библиотеку .dylib", "Dynamic Library (*.dylib)|*.dylib");
        if (!string.IsNullOrEmpty(p)) DylibPathBox.Text = p;
    }

    private void FormInput_Changed(object sender, TextChangedEventArgs e) => UpdateButtonsState();
    private void ApplePasswordBox_PasswordChanged(object sender, RoutedEventArgs e) => UpdateButtonsState();

    private void DirectInstallBtn_Click(object sender, RoutedEventArgs e)
    {
        if (_inspected is null) return;
        _state.InstallIpa(_inspected.Path, _inspected.Name);
    }

    private void SignP12Btn_Click(object sender, RoutedEventArgs e)
    {
        if (_inspected is null) return;
        var pwd = P12PasswordBox.Password ?? "";
        P12PasswordBox.Password = "";
        _state.SignWithP12AndInstall(
            ipaPath: _inspected.Path,
            p12Path: P12PathBox.Text.Trim(),
            p12Password: pwd,
            provisionPath: ProvisionPathBox.Text.Trim(),
            customBundleId: CustomBundleBox.Text.Trim(),
            customName: CustomNameBox.Text.Trim(),
            dylibPath: DylibPathBox.Text.Trim(),
            installAfter: InstallAfterSignToggle.IsChecked == true);
    }

    private void SignAppleIdBtn_Click(object sender, RoutedEventArgs e)
    {
        if (_inspected is null) return;
        var pwd = ApplePasswordBox.Password ?? "";
        var code = (Apple2FaBox.Text ?? "").Trim();
        ApplePasswordBox.Password = "";
        Apple2FaBox.Text = "";
        _state.SignWithAppleId(_inspected.Path, AppleEmailBox.Text.Trim(), pwd, code, _mode == InstallMode.PaidDeveloper);
    }

    private void OpenProSettings_Click(object sender, RoutedEventArgs e) => _state.OpenProToolsInSettings();

    private static readonly string[] SupportedDropExtensions = [".ipa", ".p12", ".mobileprovision", ".dylib"];

    private void DropZone_DragOver(object sender, DragEventArgs e)
    {
        if (ExtractSupportedDroppedFiles(e.Data).Count > 0)
        {
            e.Effects = DragDropEffects.Copy;
            DropZoneDashedRect.Stroke = (Brush)FindResource("KoffiPrimaryButtonBg");
            DropZoneBg.Background = (Brush)FindResource("KoffiAccentBgBrush");
            e.Handled = true;
        }
    }

    private void DropZone_DragLeave(object sender, DragEventArgs e)
    {
        DropZoneDashedRect.Stroke = (Brush)FindResource(_inspected is null ? "ControlStrongStrokeColorDefaultBrush" : "KoffiSuccessBrush");
        DropZoneBg.Background = (Brush)FindResource("CardBackgroundFillColorDefaultBrush");
    }

    private void DropZone_Drop(object sender, DragEventArgs e)
    {
        DropZoneDashedRect.Stroke = (Brush)FindResource(_inspected is null ? "ControlStrongStrokeColorDefaultBrush" : "KoffiSuccessBrush");
        DropZoneBg.Background = (Brush)FindResource("CardBackgroundFillColorDefaultBrush");

        var dropped = ExtractSupportedDroppedFiles(e.Data);
        if (dropped.Count == 0) return;

        string? ipa = null;
        bool hasCertAsset = false;

        foreach (var file in dropped)
        {
            var ext = Path.GetExtension(file).ToLowerInvariant();
            switch (ext)
            {
                case ".ipa":
                    ipa ??= file;
                    break;
                case ".p12":
                    P12PathBox.Text = file;
                    hasCertAsset = true;
                    break;
                case ".mobileprovision":
                    ProvisionPathBox.Text = file;
                    hasCertAsset = true;
                    break;
                case ".dylib":
                    DylibPathBox.Text = file;
                    AdvancedP12Expander.IsExpanded = true;
                    hasCertAsset = true;
                    break;
            }
        }

        if (!string.IsNullOrEmpty(ipa))
        {
            _ = LoadIpaAsync(ipa, forcedMode: hasCertAsset ? InstallMode.CertificateP12 : null);
        }
        else if (hasCertAsset)
        {
            _mode = InstallMode.CertificateP12;
            RebuildModeCards();
            UpdateModePanels();
        }

        e.Handled = true;
    }

    private static List<string> ExtractSupportedDroppedFiles(IDataObject data)
    {
        if (!data.GetDataPresent(DataFormats.FileDrop)) return [];
        if (data.GetData(DataFormats.FileDrop) is string[] files)
        {
            return files.Where(f =>
                SupportedDropExtensions.Contains(Path.GetExtension(f), StringComparer.OrdinalIgnoreCase) &&
                File.Exists(f)).ToList();
        }
        return [];
    }
}
