#requires -Version 5
<#
    手机应用卸载器 (ADB GUI)
    ------------------------------------------------------------
    · 列出设备上所有应用（包名 + 系统/用户）
    · 输入或双击选择包名，一键卸载
    · 普通卸载被拒绝时自动用 su 提权重试（系统应用需要）
    · 支持把卸掉的系统应用恢复安装
    用法：双击 PhoneAppUninstaller.cmd，或
          powershell -ExecutionPolicy Bypass -File PhoneAppUninstaller.ps1
    调试：powershell -ExecutionPolicy Bypass -File PhoneAppUninstaller.ps1 -Console
#>

param([switch]$Console, [switch]$SelfTest)

$ErrorActionPreference = 'Stop'

try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }

# ============================ adb ============================

function Find-Adb {
    $cands = @()
    $c = Get-Command adb.exe -ErrorAction SilentlyContinue
    if ($c) { $cands += $c.Source }
    $cands += (Join-Path $env:LOCALAPPDATA 'Android\Sdk\platform-tools\adb.exe')
    $cands += (Join-Path $env:ProgramFiles 'platform-tools\adb.exe')
    $cands += 'C:\platform-tools\adb.exe'
    $cands += (Join-Path $env:USERPROFILE 'platform-tools\adb.exe')
    $cands += (Join-Path $env:USERPROFILE 'Downloads\platform-tools\adb.exe')
    foreach ($p in $cands) {
        if ($p -and (Test-Path -LiteralPath $p)) { return $p }
    }
    return $null
}

$script:Adb = Find-Adb
$script:AdbPrompted = $false

function Invoke-Adb {
    param(
        [string[]]$AdbArgs = @(),
        [string]$Serial,
        [string]$ShellCmd,
        [switch]$AsRoot
    )
    if (-not $script:Adb) { throw '找不到 adb.exe，请安装 Android Platform-Tools' }

    $a = New-Object System.Collections.ArrayList
    if ($Serial) { [void]$a.AddRange(@('-s', $Serial)) }
    if ($ShellCmd) {
        $sc = $ShellCmd
        if ($AsRoot) { $sc = "su -c '$sc'" }
        [void]$a.AddRange(@('shell', $sc))
    }
    if ($AdbArgs) { [void]$a.AddRange($AdbArgs) }

    $quoted = ($a | ForEach-Object {
        $s = [string]$_
        if ($s -match '[\s"]') { '"' + ($s -replace '"', '\"') + '"' } else { $s }
    }) -join ' '

    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $script:Adb
    $psi.Arguments = $quoted
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true
    $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
    $psi.StandardErrorEncoding = [System.Text.Encoding]::UTF8

    $p = [System.Diagnostics.Process]::Start($psi)
    $out = $p.StandardOutput.ReadToEnd()
    $err = $p.StandardError.ReadToEnd()
    $p.WaitForExit()

    [pscustomobject]@{
        Out  = ($out + "`n" + $err).Trim()
        Code = $p.ExitCode
    }
}

function Get-Devices {
    $r = Invoke-Adb -AdbArgs @('devices')
    $list = @()
    foreach ($line in ($r.Out -split "`r?`n")) {
        if ($line -match '^(\S+)\s+device$') { $list += $Matches[1] }
    }
    # 逗号运算符防止单元素数组被拆成标量
    return ,$list
}

function Get-Packages {
    param([string]$Serial)
    $r = Invoke-Adb -Serial $Serial -ShellCmd 'pm list packages -f'
    $list = @()
    foreach ($line in ($r.Out -split "`r?`n")) {
        if ($line -match '^package:(\S+)=(\S+)$') {
            $path = $Matches[1]
            $name = $Matches[2]
            $kind = '用户'
            if ($path -match '^/(system|system_ext|product|vendor|oem|odm|apex|my_product)/') { $kind = '系统' }
            $list += [pscustomobject]@{ Name = $name; Kind = $kind; Path = $path }
        }
    }
    return ,$list
}

function Test-SystemPackage {
    param([string]$Serial, [string]$Package)
    $r = Invoke-Adb -Serial $Serial -ShellCmd "pm list packages -f $Package"
    if ($r.Out -match "^package:(/\S+)=$([regex]::Escape($Package))$") {
        return ($Matches[1] -match '^/(system|system_ext|product|vendor|oem|odm|apex|my_product)/')
    }
    return $false
}

function Invoke-Uninstall {
    param([string]$Serial, [string]$Package, [bool]$Thorough)
    $isSys = Test-SystemPackage -Serial $Serial -Package $Package

    if ($Thorough -and -not $isSys) {
        $r = Invoke-Adb -Serial $Serial -ShellCmd "pm uninstall $Package"
        if ($r.Out -match 'Success') { return @{ Ok = $true; Msg = '已彻底卸载（含数据）' } }
        if ($r.Out -match 'not installed') { return @{ Ok = $true; Msg = '本来就没装' } }
    }

    $r = Invoke-Adb -Serial $Serial -ShellCmd "pm uninstall --user 0 $Package"
    if ($r.Out -match 'Success') {
        $tag = if ($isSys) { '已卸载（系统应用，仅对当前用户移除）' } else { '已卸载' }
        return @{ Ok = $true; Msg = $tag }
    }
    if ($r.Out -match 'not installed') { return @{ Ok = $true; Msg = '本来就没装' } }

    # 被拒绝则提权重试
    if ($r.Out -match 'only root|SecurityException|Permission Denial|Failure') {
        $r2 = Invoke-Adb -Serial $Serial -ShellCmd "pm uninstall --user 0 $Package" -AsRoot
        if ($r2.Out -match 'Success') {
            return @{ Ok = $true; Msg = '已卸载（su 提权完成）' }
        }
        if ($r2.Out -match 'not installed') { return @{ Ok = $true; Msg = '本来就没装' } }
        if ($r2.Out -match "su: not found|permission denied|Permission denied") {
            return @{ Ok = $false; Msg = "卸载失败：该应用需要 root，但 su 不可用。`n$($r2.Out)" }
        }
        return @{ Ok = $false; Msg = "卸载失败：`n$($r2.Out)" }
    }
    return @{ Ok = $false; Msg = "卸载失败：`n$($r.Out)" }
}

function Invoke-Restore {
    param([string]$Serial, [string]$Package)
    $r = Invoke-Adb -Serial $Serial -ShellCmd "cmd package install-existing --user 0 $Package"
    if ($r.Out -match 'installed for user|Success') { return @{ Ok = $true; Msg = '已恢复安装' } }

    $r2 = Invoke-Adb -Serial $Serial -ShellCmd "cmd package install-existing --user 0 $Package" -AsRoot
    if ($r2.Out -match 'installed for user|Success') { return @{ Ok = $true; Msg = '已恢复安装（su 提权完成）' } }

    if ($r2.Out -match 'not exist|Unknown package|does not exist') {
        return @{ Ok = $false; Msg = '系统里没有这个包（可能不是系统预装，或已被彻底删除）' }
    }
    return @{ Ok = $false; Msg = "恢复失败：`n$($r2.Out)" }
}

# ============================ 控制台调试模式 ============================

if ($Console) {
    Write-Host "adb : $script:Adb"
    $devs = Get-Devices
    Write-Host "设备: $($devs -join ', ')"
    if ($devs.Count -gt 0) {
        $pk = Get-Packages -Serial $devs[0]
        Write-Host "包数量: $($pk.Count)"
        $pk | Select-Object -First 5 | Format-Table -AutoSize | Out-String | Write-Host
    }
    return
}

if ($SelfTest) {
    Write-Host "adb : $script:Adb"
    $devs = Get-Devices
    Write-Host "设备: $($devs -join ', ')"
    if ($devs.Count -gt 0) {
        $s = $devs[0]
        Write-Host ("普通查询 : " + (Invoke-Adb -Serial $s -ShellCmd 'pm list packages com.mobiletools.systemhelper').Out)
        Write-Host ("root 身份 : " + (Invoke-Adb -Serial $s -ShellCmd 'id' -AsRoot).Out)
        Write-Host ("root 查询 : " + (Invoke-Adb -Serial $s -ShellCmd 'pm list packages -u com.mobiletools.systemhelper' -AsRoot).Out)
        $sys = Get-Packages -Serial $s
        Write-Host ("系统应用数: " + (@($sys | Where-Object { $_.Kind -eq '系统' }).Count))
        Write-Host ("用户应用数: " + (@($sys | Where-Object { $_.Kind -eq '用户' }).Count))
    }
    return
}

# ============================ 界面 ============================

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

[System.Windows.Forms.Application]::EnableVisualStyles()
[System.Windows.Forms.Application]::SetCompatibleTextRenderingDefault($false)

$script:AllPkgs = @()
$script:PkgMap = @{}
$script:LastResult = $null

# ---------------- 中文名标签库 ----------------
$script:Labels = @{}
$script:LabelFile = Join-Path (Split-Path -Parent $PSCommandPath) 'labels.json'
if (Test-Path -LiteralPath $script:LabelFile) {
    try {
        $json = Get-Content -LiteralPath $script:LabelFile -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($prop in $json.PSObject.Properties) { $script:Labels[$prop.Name] = [string]$prop.Value }
    } catch {
        $script:Labels = @{}
    }
}

function Get-LabelCn {
    param([string]$Package)
    if ($script:Labels.ContainsKey($Package)) { return $script:Labels[$Package] }
    if ($Package -match 'overlay|\.rro$|_rro') { return '资源覆盖层' }
    if ($Package -like 'com.qualcomm*' -or $Package -like 'com.qti*' -or $Package -like 'vendor.qti*') { return '高通组件' }
    if ($Package -like 'com.google*') { return '谷歌组件' }
    if ($Package -like 'com.miui.*' -or $Package -like 'com.xiaomi.*' -or $Package -like 'miui.*') { return '小米组件' }
    if ($Package -like 'com.android.*') { return '安卓组件' }
    return '未知应用'
}

$f = New-Object System.Windows.Forms.Form
$f.Text = '手机应用卸载器  ·  ADB'
$f.ClientSize = New-Object System.Drawing.Size(930, 680)
$f.StartPosition = 'CenterScreen'
$f.FormBorderStyle = 'FixedSingle'
$f.MaximizeBox = $false
$f.BackColor = [System.Drawing.Color]::FromArgb(248, 249, 251)
$f.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 9)

function New-Label($text, $x, $y, $w, $h) {
    $l = New-Object System.Windows.Forms.Label
    $l.Text = $text
    $l.Location = New-Object System.Drawing.Point($x, $y)
    $l.Size = New-Object System.Drawing.Size($w, $h)
    $l.TextAlign = 'MiddleLeft'
    return $l
}

function New-Button($text, $x, $y, $w, $h) {
    $b = New-Object System.Windows.Forms.Button
    $b.Text = $text
    $b.Location = New-Object System.Drawing.Point($x, $y)
    $b.Size = New-Object System.Drawing.Size($w, $h)
    $b.FlatStyle = 'System'
    $b.UseVisualStyleBackColor = $true
    return $b
}

# --- 设备行 ---
$f.Controls.Add((New-Label '设备' 12 14 36 24))
$cboDev = New-Object System.Windows.Forms.ComboBox
$cboDev.Location = New-Object System.Drawing.Point(52, 12)
$cboDev.Size = New-Object System.Drawing.Size(250, 24)
$cboDev.DropDownStyle = 'DropDownList'
$f.Controls.Add($cboDev)

$btnReloadDev = New-Button '刷新设备' 310 11 78 26
$f.Controls.Add($btnReloadDev)

$lblAdb = New-Label '' 396 14 520 24
$lblAdb.ForeColor = [System.Drawing.Color]::FromArgb(120, 120, 120)
$f.Controls.Add($lblAdb)

# --- 搜索行 ---
$f.Controls.Add((New-Label '搜索' 12 52 36 24))
$txtFilter = New-Object System.Windows.Forms.TextBox
$txtFilter.Location = New-Object System.Drawing.Point(52, 50)
$txtFilter.Size = New-Object System.Drawing.Size(300, 24)
$f.Controls.Add($txtFilter)

$chkThird = New-Object System.Windows.Forms.CheckBox
$chkThird.Text = '只看用户应用'
$chkThird.Location = New-Object System.Drawing.Point(366, 50)
$chkThird.Size = New-Object System.Drawing.Size(120, 24)
$f.Controls.Add($chkThird)

$lblCount = New-Label '' 500 52 200 24
$lblCount.ForeColor = [System.Drawing.Color]::FromArgb(120, 120, 120)
$f.Controls.Add($lblCount)

# --- 列表 ---
$lst = New-Object System.Windows.Forms.ListView
$lst.Location = New-Object System.Drawing.Point(12, 80)
$lst.Size = New-Object System.Drawing.Size(600, 322)
$lst.View = 'Details'
$lst.FullRowSelect = $true
$lst.MultiSelect = $false
$lst.HideSelection = $false
$lst.GridLines = $false
$lst.HeaderStyle = 'Nonclickable'
[void]$lst.Columns.Add('中文名', 150)
[void]$lst.Columns.Add('包名', 360)
[void]$lst.Columns.Add('类型', 70)
$f.Controls.Add($lst)

# --- 右侧操作区 ---
$f.Controls.Add((New-Label '包名（可直接输入或双击左侧列表）' 628 80 290 24))

$txtPkg = New-Object System.Windows.Forms.TextBox
$txtPkg.Location = New-Object System.Drawing.Point(628, 104)
$txtPkg.Size = New-Object System.Drawing.Size(290, 26)
$txtPkg.Font = New-Object System.Drawing.Font('Consolas', 9.5)
$f.Controls.Add($txtPkg)

$btnUninstall = New-Button '卸  载' 628 146 140 44
$btnUninstall.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 10, [System.Drawing.FontStyle]::Bold)
$btnUninstall.ForeColor = [System.Drawing.Color]::FromArgb(178, 34, 34)
$f.Controls.Add($btnUninstall)

$btnRestore = New-Button '恢复安装' 778 146 140 44
$f.Controls.Add($btnRestore)

$chkThorough = New-Object System.Windows.Forms.CheckBox
$chkThorough.Text = '彻底卸载（连同数据，仅用户应用）'
$chkThorough.Location = New-Object System.Drawing.Point(628, 202)
$chkThorough.Size = New-Object System.Drawing.Size(290, 24)
$f.Controls.Add($chkThorough)

$btnCopy = New-Button '复制包名' 628 234 140 28
$f.Controls.Add($btnCopy)

$btnClearLog = New-Button '清空日志' 778 234 140 28
$f.Controls.Add($btnClearLog)

$btnEditLabels = New-Button '编辑名称库' 628 268 140 28
$f.Controls.Add($btnEditLabels)

$lblTip = New-Label '提示：卸载被拒时自动 su 提权重试；中文名来自 labels.json，可自行补充。' 628 306 290 46
$lblTip.ForeColor = [System.Drawing.Color]::FromArgb(140, 140, 140)
$f.Controls.Add($lblTip)

# --- 日志 ---
$f.Controls.Add((New-Label '日志' 12 410 60 22))
$txtLog = New-Object System.Windows.Forms.TextBox
$txtLog.Location = New-Object System.Drawing.Point(12, 434)
$txtLog.Size = New-Object System.Drawing.Size(906, 232)
$txtLog.Multiline = $true
$txtLog.ReadOnly = $true
$txtLog.ScrollBars = 'Vertical'
$txtLog.BackColor = [System.Drawing.Color]::FromArgb(252, 252, 253)
$txtLog.Font = New-Object System.Drawing.Font('Consolas', 9)
$f.Controls.Add($txtLog)

function Write-Log {
    param([string]$Text, [string]$Level = 'info')
    $stamp = (Get-Date).ToString('HH:mm:ss')
    $prefix = switch ($Level) {
        'ok'   { '[OK]  ' }
        'err'  { '[FAIL]' }
        'warn' { '[!]   ' }
        default { '[..]  ' }
    }
    $txtLog.AppendText("$stamp $prefix $Text`r`n")
}

function Get-CurrentSerial {
    if ($cboDev.Items.Count -eq 0) { return $null }
    if (-not $cboDev.SelectedItem) { return $null }
    return $cboDev.SelectedItem.ToString()
}

function Update-PkgList {
    $lst.BeginUpdate()
    $lst.Items.Clear()
    $kw = $txtFilter.Text.Trim()
    $onlyUser = $chkThird.Checked
    $n = 0
    foreach ($p in $script:AllPkgs) {
        if ($onlyUser -and $p.Kind -eq '系统') { continue }
        if ($kw -and ($p.Name -notlike "*$kw*") -and ($p.Label -notlike "*$kw*")) { continue }
        $item = New-Object System.Windows.Forms.ListViewItem($p.Label)
        [void]$item.SubItems.Add($p.Name)
        [void]$item.SubItems.Add($p.Kind)
        if ($p.Kind -eq '用户') { $item.ForeColor = [System.Drawing.Color]::FromArgb(20, 90, 160) }
        $item.Tag = $p
        [void]$lst.Items.Add($item)
        $n++
    }
    $lst.EndUpdate()
    $lblCount.Text = "命中 $n / 共 $($script:AllPkgs.Count) 个"
}

function Load-Packages {
    $serial = Get-CurrentSerial
    if (-not $serial) { return }
    Write-Log "读取 $serial 的应用列表…"
    $f.Cursor = [System.Windows.Forms.Cursors]::WaitCursor
    try {
        $list = Get-Packages -Serial $serial
        $script:PkgMap = @{}
        $script:AllPkgs = @()
        foreach ($v in $list) {
            $script:PkgMap[$v.Name] = $v.Kind
            $script:AllPkgs += [pscustomobject]@{
                Name  = $v.Name
                Kind  = $v.Kind
                Path  = $v.Path
                Label = (Get-LabelCn $v.Name)
            }
        }
        $script:AllPkgs = @($script:AllPkgs | Sort-Object Label, Name)
        Update-PkgList
        $named = @($script:AllPkgs | Where-Object { $script:Labels.ContainsKey($_.Name) }).Count
        Write-Log "共 $($script:AllPkgs.Count) 个应用，$named 个有中文名，其余按厂商归类" 'ok'
    } catch {
        Write-Log "读取失败：$($_.Exception.Message)" 'err'
    } finally {
        $f.Cursor = [System.Windows.Forms.Cursors]::Default
    }
}

function Load-Devices {
    $cboDev.Items.Clear()

    # 找不到 adb 时让用户手动指定一次
    if (-not $script:Adb -and -not $script:AdbPrompted) {
        $script:AdbPrompted = $true
        $dlg = New-Object System.Windows.Forms.OpenFileDialog
        $dlg.Title = '未自动找到 adb.exe，请手动选择（Platform-Tools 目录下）'
        $dlg.Filter = 'adb.exe|adb.exe|所有文件|*.*'
        if ($dlg.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
            $script:Adb = $dlg.FileName
        }
    }

    $lblAdb.Text = if ($script:Adb) { $script:Adb } else { '未找到 adb.exe' }
    if (-not $script:Adb) {
        Write-Log '未找到 adb.exe，请安装 Android Platform-Tools 并加入 PATH' 'err'
        return
    }
    try {
        $devs = Get-Devices
        if ($devs.Count -eq 0) {
            Write-Log '没有检测到设备。请插好数据线并开启 USB 调试。' 'warn'
            $script:AllPkgs = @()
            Update-PkgList
            return
        }
        foreach ($d in $devs) { [void]$cboDev.Items.Add($d) }
        $cboDev.SelectedIndex = 0
        Write-Log "检测到 $($devs.Count) 台设备" 'ok'
        Load-Packages
    } catch {
        Write-Log "读取设备失败：$($_.Exception.Message)" 'err'
    }
}

# ---------------------------- 事件 ----------------------------

$btnReloadDev.Add_Click({ Load-Devices })
$cboDev.Add_SelectedIndexChanged({ Load-Packages })
$txtFilter.Add_TextChanged({ Update-PkgList })
$chkThird.Add_CheckedChanged({ Update-PkgList })

$lst.Add_SelectedIndexChanged({
    if ($lst.SelectedItems.Count -gt 0) {
        $txtPkg.Text = $lst.SelectedItems[0].SubItems[1].Text
    }
})
# 某些情况下 SelectedIndexChanged 在程序化赋值时不触发，这里再兜一层
$lst.Add_ItemSelectionChanged({
    if ($lst.SelectedItems.Count -gt 0) {
        $txtPkg.Text = $lst.SelectedItems[0].SubItems[1].Text
    }
})
$lst.Add_MouseClick({
    param($sender, $e)
    $hit = $lst.GetItemAt($e.X, $e.Y)
    if ($hit) { $txtPkg.Text = $hit.SubItems[1].Text }
})
$lst.Add_DoubleClick({
    if ($lst.SelectedItems.Count -gt 0) {
        $txtPkg.Text = $lst.SelectedItems[0].SubItems[1].Text
        $btnUninstall.PerformClick()
    }
})

$btnCopy.Add_Click({
    if ($txtPkg.Text.Trim()) { [System.Windows.Forms.Clipboard]::SetText($txtPkg.Text.Trim()) ; Write-Log "已复制：$($txtPkg.Text.Trim())" }
})

$btnClearLog.Add_Click({ $txtLog.Clear() })

$btnEditLabels.Add_Click({
    if (Test-Path -LiteralPath $script:LabelFile) {
        Start-Process notepad.exe -ArgumentList ('"' + $script:LabelFile + '"')
        Write-Log "已打开名称库，改完保存后点「刷新设备」生效：$($script:LabelFile)"
    } else {
        [void][System.Windows.Forms.MessageBox]::Show("名称库文件不存在：`n$($script:LabelFile)")
    }
})

$btnUninstall.Add_Click({
    $serial = Get-CurrentSerial
    $pkg = $txtPkg.Text.Trim()
    if (-not $serial) { [void][System.Windows.Forms.MessageBox]::Show('还没选择设备'); return }
    if (-not $pkg) { [void][System.Windows.Forms.MessageBox]::Show('请输入或选择包名'); return }
    if ($pkg -notmatch '^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z0-9_]+)+$') {
        [void][System.Windows.Forms.MessageBox]::Show("`"$pkg`" 不像合法包名"); return
    }

    $pkgLabel = Get-LabelCn $pkg
    $warn = ''
    if ($pkg -match 'inputmethod|\.ime\.|keyboard|sogou|baidu\.input') {
        $warn = "`n`n⚠ 这是输入法。如果它是你唯一的键盘，卸完将无法输入文字。"
    }
    $ans = [System.Windows.Forms.MessageBox]::Show(
        "确认卸载？`n`n$pkgLabel`n$pkg`n$warn",
        '确认卸载',
        [System.Windows.Forms.MessageBoxButtons]::YesNo,
        [System.Windows.Forms.MessageBoxIcon]::Warning)
    if ($ans -ne 'Yes') { return }

    $f.Cursor = [System.Windows.Forms.Cursors]::WaitCursor
    Write-Log "卸载 $pkgLabel（$pkg）…"
    try {
        $res = Invoke-Uninstall -Serial $serial -Package $pkg -Thorough $chkThorough.Checked
        if ($res.Ok) {
            Write-Log "$pkg ：$($res.Msg)" 'ok'
            $script:AllPkgs = @($script:AllPkgs | Where-Object { $_.Name -ne $pkg })
            Update-PkgList
        } else {
            Write-Log "$pkg ：$($res.Msg -replace "`n", ' | ')" 'err'
            [void][System.Windows.Forms.MessageBox]::Show($res.Msg, '卸载失败', 'OK', 'Error')
        }
    } catch {
        Write-Log "异常：$($_.Exception.Message)" 'err'
    } finally {
        $f.Cursor = [System.Windows.Forms.Cursors]::Default
        $script:LastResult = $res
    }
})

$btnRestore.Add_Click({
    $serial = Get-CurrentSerial
    $pkg = $txtPkg.Text.Trim()
    if (-not $serial) { [void][System.Windows.Forms.MessageBox]::Show('还没选择设备'); return }
    if (-not $pkg) { [void][System.Windows.Forms.MessageBox]::Show('请输入包名'); return }

    $f.Cursor = [System.Windows.Forms.Cursors]::WaitCursor
    Write-Log "恢复 $(Get-LabelCn $pkg)（$pkg）…"
    try {
        $res = Invoke-Restore -Serial $serial -Package $pkg
        if ($res.Ok) {
            Write-Log "$pkg ：$($res.Msg)" 'ok'
            Load-Packages
        } else {
            Write-Log "$pkg ：$($res.Msg -replace "`n", ' | ')" 'err'
            [void][System.Windows.Forms.MessageBox]::Show($res.Msg, '恢复失败', 'OK', 'Error')
        }
    } catch {
        Write-Log "异常：$($_.Exception.Message)" 'err'
    } finally {
        $f.Cursor = [System.Windows.Forms.Cursors]::Default
    }
})

# 回车直接卸载
$txtPkg.Add_KeyDown({
    param($sender, $e)
    if ($e.KeyCode -eq [System.Windows.Forms.Keys]::Enter) { $btnUninstall.PerformClick() }
})
$txtFilter.Add_KeyDown({
    param($sender, $e)
    if ($e.KeyCode -eq [System.Windows.Forms.Keys]::Enter -and $lst.Items.Count -gt 0) {
        $lst.Items[0].Selected = $true
        $txtPkg.Text = $lst.Items[0].Text
    }
})

$f.Add_Shown({
    Write-Log '就绪。插上手机 → 开启 USB 调试 → 点「刷新设备」。'
    Load-Devices
})

[void]$f.ShowDialog()
