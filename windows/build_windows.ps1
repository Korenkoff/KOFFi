param(
    [switch]$Offline,
    [switch]$SkipTests,
    [ValidateSet("win-x64", "win-arm64")]
    [string]$Runtime = "win-x64",
    [switch]$AllArchitectures,
    [switch]$BuildInstaller
)

$ErrorActionPreference = "Stop"
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
$Root = Split-Path -Parent $MyInvocation.MyCommand.Path
Set-Location $Root

$Version = (Get-Content "$Root\VERSION" -Raw).Trim()
$Runtimes = if ($AllArchitectures) { @("win-x64", "win-arm64") } else { @($Runtime) }

Write-Host "=== KOFFi for Windows v$Version ($($Runtimes -join ', ')) ===" -ForegroundColor Cyan

function Fetch-CatalogFile {
    param([string]$Name, [string[]]$Urls)
    $Dest = Join-Path $Root "Resources\Catalog\$Name"
    if (-not $Offline) {
        foreach ($Url in $Urls) {
            try {
                $Tmp = "$Dest.tmp"
                Invoke-WebRequest -Uri $Url -OutFile $Tmp -TimeoutSec 15 -UseBasicParsing
                if ((Get-Item $Tmp).Length -gt 0) {
                    Move-Item $Tmp $Dest -Force
                    Write-Host "Обновлена база: $Name" -ForegroundColor Green
                    return
                }
            } catch {
                if (Test-Path "$Dest.tmp") { Remove-Item "$Dest.tmp" -Force }
            }
        }
    }
    if (Test-Path $Dest) {
        Write-Host "Использована локальная база: $Name" -ForegroundColor Yellow
    }
}

Fetch-CatalogFile "catalog.txt" @(
    "https://raw.githubusercontent.com/krohoborapp/krohobor/main/catalog.txt",
    "https://cdn.jsdelivr.net/gh/krohoborapp/krohobor@main/catalog.txt"
)
Fetch-CatalogFile "AppsList.txt" @(
    "https://raw.githubusercontent.com/kda2495/IPA_Downloader/main/Files/AppsList.txt",
    "https://cdn.jsdelivr.net/gh/kda2495/IPA_Downloader@main/Files/AppsList.txt"
)
Fetch-CatalogFile "availability.json" @(
    "https://raw.githubusercontent.com/krohoborapp/krohobor/data/availability.json",
    "https://cdn.jsdelivr.net/gh/krohoborapp/krohobor@data/availability.json"
)

if (-not $SkipTests) {
    Write-Host "Запуск юнит-тестов KOFFi.Core..." -ForegroundColor Cyan
    dotnet test "$Root\tests\KOFFi.Core.Tests\KOFFi.Core.Tests.csproj" -c Release
    if ($LASTEXITCODE -ne 0) { throw "Юнит-тесты KOFFi.Core завершились с ошибкой ($LASTEXITCODE)." }
}

$DistDir = Join-Path $Root "dist"
New-Item -ItemType Directory -Path $DistDir -Force | Out-Null

$BuiltArtifacts = New-Object System.Collections.Generic.List[string]

foreach ($Rid in $Runtimes) {
    $Arch = if ($Rid -eq "win-arm64") { "arm64" } else { "x64" }
    $PublishDir = Join-Path $Root "publish\KOFFi-$Version-$Rid"
    if (Test-Path $PublishDir) { Remove-Item $PublishDir -Recurse -Force }

    Write-Host "Сборка KOFFi.Windows ($Rid, self-contained)..." -ForegroundColor Cyan
    dotnet publish "$Root\src\KOFFi.Windows\KOFFi.Windows.csproj" `
        -c Release `
        -r $Rid `
        --self-contained true `
        -p:PublishReadyToRun=true `
        -o $PublishDir
    if ($LASTEXITCODE -ne 0) { throw "Сборка dotnet publish ($Rid) завершилась с ошибкой ($LASTEXITCODE)." }

    $HelpersOut = Join-Path $PublishDir "Helpers"
    New-Item -ItemType Directory -Path $HelpersOut -Force | Out-Null

    # Prefer architecture-specific Helpers\<rid>\ then fallback to Helpers\
    $ArchHelpers = Join-Path $Root "Helpers\$Rid"
    $CommonHelpers = Join-Path $Root "Helpers"
    if (Test-Path $ArchHelpers) {
        Copy-Item "$ArchHelpers\*" $HelpersOut -Recurse -Force
        Write-Host "Вшиты движки из .\Helpers\$Rid\" -ForegroundColor Green
    } elseif (Test-Path $CommonHelpers) {
        Get-ChildItem $CommonHelpers -File | Copy-Item -Destination $HelpersOut -Force
        Write-Host "Вшиты движки из .\Helpers\" -ForegroundColor Green
    }

    foreach ($Tool in @("ipatool.exe", "zsign.exe")) {
        $Target = Join-Path $HelpersOut $Tool
        if (-not (Test-Path $Target)) {
            $Found = Get-Command $Tool -ErrorAction SilentlyContinue
            if ($Found) {
                Copy-Item $Found.Source $Target -Force
                Write-Host "Вшит движок из PATH: $Tool" -ForegroundColor Green
            } elseif ($Tool -eq "ipatool.exe" -and -not $Offline) {
                $Nonce = [guid]::NewGuid().ToString("N")
                $TmpZip = Join-Path $env:TEMP "koffi-ipatool-$Rid-$Nonce.zip"
                $TmpExt = Join-Path $env:TEMP "koffi-ipatool-$Rid-$Nonce"
                try {
                    Write-Host "Скачиваем ipatool-rs с GitHub Releases..." -ForegroundColor Cyan
                    Invoke-WebRequest -Uri "https://github.com/Kosthi/ipatool-rs/releases/latest/download/ipatool-rs-x86_64-pc-windows-msvc.zip" -OutFile $TmpZip -TimeoutSec 45 -UseBasicParsing
                    Expand-Archive -Path $TmpZip -DestinationPath $TmpExt -Force
                    $Exe = Get-ChildItem -Path $TmpExt -Filter "ipatool*.exe" -Recurse | Select-Object -First 1
                    if ($Exe -and $Exe.Length -ge 1024) {
                        $Header = New-Object byte[] 2
                        $Fs = [System.IO.File]::OpenRead($Exe.FullName)
                        try { [void]$Fs.Read($Header, 0, 2) } finally { $Fs.Dispose() }
                        if ($Header[0] -eq 0x4D -and $Header[1] -eq 0x5A) {
                            Copy-Item $Exe.FullName $Target -Force
                            Write-Host "Вшит ipatool.exe (Kosthi/ipatool-rs)" -ForegroundColor Green
                        }
                    }
                } catch {
                    Write-Host "Не удалось скачать ipatool.exe автоматически (скачается при первом запуске)" -ForegroundColor Yellow
                } finally {
                    Remove-Item $TmpZip -Force -ErrorAction SilentlyContinue
                    Remove-Item $TmpExt -Recurse -Force -ErrorAction SilentlyContinue
                }
            } else {
                Write-Host "Примечание: $Tool не найден в .\Helpers или PATH (опционально для подписи .p12)" -ForegroundColor Yellow
            }
        }
    }

    $ZipPath = Join-Path $DistDir "KOFFi-$Version-$Rid-portable.zip"
    if (Test-Path $ZipPath) { Remove-Item $ZipPath -Force }
    Compress-Archive -Path "$PublishDir\*" -DestinationPath $ZipPath
    $BuiltArtifacts.Add($ZipPath)
    Write-Host "Готов портативный архив: $ZipPath" -ForegroundColor Green

    if ($BuildInstaller) {
        $IsccCmd = Get-Command "ISCC.exe" -ErrorAction SilentlyContinue
        $IsccPath = if ($IsccCmd) { $IsccCmd.Source } else { $null }
        if (-not $IsccPath) {
            foreach ($Candidate in @(
                "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe",
                "${env:ProgramFiles}\Inno Setup 6\ISCC.exe",
                "${env:LOCALAPPDATA}\Programs\Inno Setup 6\ISCC.exe"
            )) {
                if (Test-Path $Candidate) { $IsccPath = $Candidate; break }
            }
        }

        if ($IsccPath) {
            Write-Host "Сборка локального инсталлятора KOFFi-Setup-$Version-$Arch.exe (Inno Setup)..." -ForegroundColor Cyan
            & $IsccPath "/DMyAppVersion=$Version" "/DArch=$Arch" "/DPublishDir=$PublishDir" "$Root\installer\KOFFi.iss"
            if ($LASTEXITCODE -ne 0) { throw "ISCC.exe завершился с ошибкой ($LASTEXITCODE)." }
            $SetupExe = Join-Path $DistDir "KOFFi-Setup-$Version-$Arch.exe"
            if (Test-Path $SetupExe) {
                $BuiltArtifacts.Add($SetupExe)
                Write-Host "Готов локальный инсталлятор: $SetupExe" -ForegroundColor Green
            }
        } else {
            Write-Host "Inno Setup 6 (ISCC.exe) не найден — шаг .exe-установщика пропущен." -ForegroundColor Yellow
            Write-Host "Чтобы собрать .exe-инсталлятор, установите Inno Setup 6 командой: winget install JRSoftware.InnoSetup" -ForegroundColor Cyan
        }
    }
}

# Write SHA256SUMS.txt for all produced dist artifacts
if ($BuiltArtifacts.Count -gt 0) {
    $SumsPath = Join-Path $DistDir "SHA256SUMS.txt"
    $Lines = foreach ($Artifact in $BuiltArtifacts) {
        $Hash = (Get-FileHash -Path $Artifact -Algorithm SHA256).Hash.ToLowerInvariant()
        "$Hash  $(Split-Path -Leaf $Artifact)"
    }
    Set-Content -Path $SumsPath -Value $Lines -Encoding ASCII
    Write-Host "Контрольные суммы сохранены: $SumsPath" -ForegroundColor Green
}
