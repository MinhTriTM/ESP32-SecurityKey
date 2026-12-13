# Biên dịch sketch cổng quản trị cho MỘT key cụ thể (Windows).
#
# SEC-2026-12-14-360: không còn bin dùng chung/mật khẩu mặc định. Bắt buộc đặt
# mật khẩu riêng cho key này qua biến môi trường, ví dụ:
#   $env:ADMIN_AP_PASS = 'mat-khau-rieng-cua-key-nay'
#   powershell -ExecutionPolicy Bypass -File scripts/build_admin.ps1
# Bin ra ở .tooling/admin-portal-out/ để nạp cục bộ, KHÔNG đưa vào web nạp.
$ErrorActionPreference = 'Stop'
$Root = Split-Path -Parent $PSScriptRoot
$env:ARDUINO_DIRECTORIES_DATA = Join-Path $Root '.tooling/data'
$BuildDir = Join-Path $Root '.tooling/build-admin'
$Header = Join-Path $Root 'firmware/admin_portal/admin_pass.h'
# SHA-256 của mật khẩu mặc định cũ đã công khai: cấm dùng lại (chỉ lưu băm).
$OldDefaultSha256 = '80d78223b5098747a66621b506b836f8b60e81ec7ec5db2af181d013e84e6d0d'

$Pass = $env:ADMIN_AP_PASS
if (-not $Pass -or $Pass.Length -lt 12) {
    Write-Output 'Thiếu ADMIN_AP_PASS (ít nhất 12 ký tự, riêng cho key này). Dừng lại.'
    exit 1
}
if ($Pass -notmatch '^[A-Za-z0-9._!@#%+=:-]+$') {
    Write-Output 'ADMIN_AP_PASS chỉ gồm chữ/số và . _ ! @ # % + = : - để nhúng an toàn.'
    exit 1
}
$Sha = [System.Security.Cryptography.SHA256]::Create()
$Hash = -join ($Sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($Pass)) |
    ForEach-Object { $_.ToString('x2') })
if ($Hash -eq $OldDefaultSha256) {
    Write-Output 'ADMIN_AP_PASS trùng mật khẩu mặc định cũ đã công khai. Đổi mật khẩu khác.'
    exit 1
}

try {
    Set-Content -Path $Header -Encoding ascii -Value @(
        '#pragma once'
        "#define ADMIN_AP_PASS `"$Pass`""
    )
    & (Join-Path $Root '.tooling/arduino-cli/arduino-cli.exe') compile `
        --fqbn 'esp32:esp32:esp32s3:CDCOnBoot=cdc,USBMode=default,FlashMode=dio,PSRAM=opi' `
        --build-path $BuildDir (Join-Path $Root 'firmware/admin_portal')
    if ($LASTEXITCODE -ne 0) { exit 1 }
} finally {
    Remove-Item $Header -ErrorAction SilentlyContinue
}

$merged = Join-Path $BuildDir 'admin_portal.ino.merged.bin'
if (-not (Test-Path $merged)) { Write-Output 'Thiếu file gộp, dừng lại.'; exit 1 }
python -c "import sys;d=open(r'$merged','rb').read(4);sys.exit(0 if d[:1]==b'\xe9' else 1)"
if ($LASTEXITCODE -ne 0) { Write-Output 'Bin gộp thiếu bootloader (byte đầu không phải 0xE9).'; exit 1 }

$Out = Join-Path $Root '.tooling/admin-portal-out'
New-Item -ItemType Directory -Force -Path $Out | Out-Null
Copy-Item $merged (Join-Path $Out 'admin_portal.ino.merged.bin')
Write-Output "Xong cổng quản trị cho key này: $Out/admin_portal.ino.merged.bin"
Write-Output 'Bin này mang mật khẩu riêng của key: nạp cục bộ, không phát hành qua web.'
