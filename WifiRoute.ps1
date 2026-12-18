<#
    무선랜 정책 라우팅 관리 도구
    - 특정 목적지(도메인/IP)를 지정한 네트워크 인터페이스(장치)로만 보내도록
      영구(재부팅 후에도 유지) 라우트를 추가/삭제/조회합니다.
    - 게이트웨이 IP를 고정 저장하지 않고 "이 목적지는 이 인터페이스로" 규칙만
      저장해두고, 실행할 때마다 해당 인터페이스의 "현재" 게이트웨이를 조회해서
      라우트를 다시 씁니다. 그래서 같은 무선랜 장치가 다른 네트워크(SSID)에
      붙어 게이트웨이가 바뀌어도 자동으로 따라갑니다.
    - -Sync 로 실행하면 메뉴 없이 규칙을 조용히 동기화합니다 (작업 스케줄러용).
    - -AddTarget/-Interface/-Metric, -RemoveTarget, -InstallTask, -UninstallTask,
      -Status, -SetDefault, -ClearDefault 파라미터로 메뉴 없이 스크립트로도 조작할 수 있습니다.
    - -AddTarget 은 쉼표로 여러 개를 한 번에 줄 수 있고(관리자 확인 1회), -Dns "8.8.8.8" 로 조회에 쓸
      DNS 서버를 지정합니다. 도메인 규칙은 기본적으로 A 레코드 "전체"를 라우트로 만들고, 동기화할 때마다
      다시 조회해서 새 IP는 추가, 사라진 IP는 제거합니다 (-FirstOnly 면 첫 번째 IP만).
    - -SetDefault "인터페이스이름" : 그 인터페이스를 시스템 "기본 경로"로 강제 고정
      (인터페이스 메트릭을 낮춰서 동기화 때마다 재적용). 목적지별 규칙과 반대로,
      "이건 기본으로, 특정 목적지만 다른 인터페이스로" 구성을 만들 때 사용.
#>

param(
    [switch]$Sync,
    [switch]$Status,
    [switch]$InstallTask,
    [switch]$UninstallTask,
    [string]$AddTarget,
    [string]$Interface,
    [int]$Metric = 1,
    [string]$RemoveTarget,
    [string]$SetDefault,
    [string]$MoveAllTo,
    [string]$SetRuleInterface,
    [string]$ImportRules,
    [ValidateSet('merge', 'replace')][string]$ImportMode = 'merge',
    [switch]$ClearDefault,
    [string]$Dns,
    [switch]$FirstOnly,
    [string]$DataDir          # 자동 동기화 작업이 보호된 사본으로 실행될 때, 규칙/설정 파일이 있는 설치 폴더
)

$ScriptDir   = Split-Path -Parent $PSCommandPath
# 규칙/설정 파일은 사용자 폴더(앱이 읽고 쓴다)에 있고, 관리자 권한으로 쓰는 로그/상태 파일과
# 자동 동기화용 스크립트 사본은 일반 사용자가 못 고치는 보호 폴더(%ProgramData%\NetMonitor)에 둔다.
# (SYSTEM 작업이 사용자 쓰기 가능 폴더의 스크립트를 실행하면 권한 상승 통로가 된다.)
$ProtectedDir = Join-Path $env:ProgramData 'NetMonitor'
$DataBase    = if ($DataDir) { $DataDir } else { $ScriptDir }
$ConfigPath  = Join-Path $DataBase 'WifiRoute.config.json'
$DefaultPath = Join-Path $DataBase 'WifiRoute.default.json'
$LogPath     = Join-Path $ProtectedDir 'WifiRoute.log'
$StatePath   = Join-Path $ProtectedDir 'WifiRoute.state.json'   # 규칙별로 마지막에 만든 IP 목록 (사라진 IP 정리용)
$TaskName    = 'WifiRouteSync'

# ── 입력 검증 (UAC 승격 전에 한다) ───────────────────────────────
# 값이 승격 재실행 명령줄에 그대로 들어가므로 따옴표/제어문자/끝의 역슬래시는 거부한다.
foreach ($kv in @{ AddTarget = $AddTarget; Interface = $Interface; RemoveTarget = $RemoveTarget; SetDefault = $SetDefault
                   MoveAllTo = $MoveAllTo; SetRuleInterface = $SetRuleInterface; Dns = $Dns; DataDir = $DataDir
                   ImportRules = $ImportRules }.GetEnumerator()) {
    $v = [string]$kv.Value
    if ($v -and ($v -match '["\x00-\x1f]' -or $v.EndsWith('\'))) {
        Write-Host "잘못된 문자가 들어 있어 거부합니다: -$($kv.Key)" -ForegroundColor Red
        exit 1
    }
}
if ($Dns) {
    $dnsIp = $null
    if (-not ([ipaddress]::TryParse($Dns.Trim(), [ref]$dnsIp)) -or $dnsIp.AddressFamily -ne 'InterNetwork') {
        Write-Host "DNS 서버는 IPv4 주소여야 합니다: $Dns" -ForegroundColor Red
        exit 1
    }
}
if ($DataDir -and -not (Test-Path -LiteralPath $DataDir -PathType Container)) {
    Write-Host "-DataDir 폴더가 없습니다: $DataDir" -ForegroundColor Red
    exit 1
}

# 목적지: IP이거나, 공백/따옴표/셸 특수문자가 없는 호스트 이름
$HostPattern = '^[^\s"''`$;&|<>\\/:@%^()\[\]{}*?=#!~,]{1,253}$'
function Test-SafeTarget {
    param([string]$Target)
    if ([string]::IsNullOrWhiteSpace($Target)) { return $false }
    if ($Target -as [ipaddress]) { return $true }
    return ($Target -match $HostPattern -and -not $Target.StartsWith('.') -and -not $Target.EndsWith('.'))
}

# ── 관리자 권한 확인 및 자동 재실행 ─────────────────────────────
function Test-Admin {
    $principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Get-ReinvokeArgs {
    $parts = @()
    if ($Sync) { $parts += '-Sync' }
    if ($Status) { $parts += '-Status' }
    if ($InstallTask) { $parts += '-InstallTask' }
    if ($UninstallTask) { $parts += '-UninstallTask' }
    if ($AddTarget) { $parts += "-AddTarget `"$AddTarget`"" }
    if ($Interface) { $parts += "-Interface `"$Interface`"" }
    if ($PSBoundParameters.ContainsKey('Metric')) { $parts += "-Metric $Metric" }
    if ($RemoveTarget) { $parts += "-RemoveTarget `"$RemoveTarget`"" }
    if ($SetDefault) { $parts += "-SetDefault `"$SetDefault`"" }
    if ($MoveAllTo) { $parts += "-MoveAllTo `"$MoveAllTo`"" }
    if ($SetRuleInterface) { $parts += "-SetRuleInterface `"$SetRuleInterface`"" }
    if ($ImportRules) { $parts += "-ImportRules `"$ImportRules`" -ImportMode $ImportMode" }
    if ($ClearDefault) { $parts += '-ClearDefault' }
    if ($Dns) { $parts += "-Dns `"$Dns`"" }
    if ($FirstOnly) { $parts += '-FirstOnly' }
    if ($DataDir) { $parts += "-DataDir `"$DataDir`"" }
    return ($parts -join ' ')
}

if (-not (Test-Admin)) {
    $reArgs = Get-ReinvokeArgs
    if ($reArgs) {
        Start-Process powershell -Verb RunAs -Wait -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`" $reArgs"
    }
    else {
        Write-Host "관리자 권한이 필요합니다. 관리자 권한으로 다시 실행합니다..." -ForegroundColor Yellow
        Start-Process powershell -Verb RunAs -ArgumentList "-NoExit -ExecutionPolicy Bypass -File `"$PSCommandPath`""
    }
    exit
}

# ── 보호 폴더 (로그/상태/자동 동기화용 스크립트 사본) ─────────────────
# 관리자·SYSTEM만 쓸 수 있고 일반 사용자는 읽기만 가능. 일반 사용자가 미리 만들어 둔 폴더나
# 링크(정션)일 수 있으므로, 소유자가 관리자/SYSTEM이고 링크가 아닐 때만 믿고 아니면 지우고 다시 만든다.
function Ensure-ProtectedDir {
    $ok = $false
    if (Test-Path -LiteralPath $ProtectedDir) {
        $item = Get-Item -LiteralPath $ProtectedDir -Force
        $owner = (Get-Acl -LiteralPath $ProtectedDir).GetOwner([Security.Principal.SecurityIdentifier]).Value
        $isLink = [bool]($item.Attributes -band [IO.FileAttributes]::ReparsePoint)
        $ok = $item.PSIsContainer -and -not $isLink -and ($owner -eq 'S-1-5-32-544' -or $owner -eq 'S-1-5-18')
    }
    if ($ok) { return }
    if (Test-Path -LiteralPath $ProtectedDir) { & cmd.exe /c rmdir /s /q "`"$ProtectedDir`"" | Out-Null }
    New-Item -ItemType Directory -Path $ProtectedDir -Force | Out-Null
    & icacls.exe $ProtectedDir /inheritance:r /grant:r '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-32-545:(OI)(CI)RX' | Out-Null
}

try {
    Ensure-ProtectedDir
    # 예전 버전이 설치 폴더에 두던 상태 파일을 한 번 옮긴다 (사라진 IP 정리 정보 유지)
    $oldState = Join-Path $DataBase 'WifiRoute.state.json'
    if ((Test-Path -LiteralPath $oldState) -and -not (Test-Path -LiteralPath $StatePath)) { Copy-Item -LiteralPath $oldState $StatePath -ErrorAction SilentlyContinue }
    # 자동 동기화 작업을 이미 설치했다면, 새 버전 스크립트로 보호 사본도 갱신한다
    $protScript = Join-Path $ProtectedDir 'WifiRoute.ps1'
    if ((Test-Path -LiteralPath $protScript) -and ($PSCommandPath -ne $protScript) -and
        ((Get-FileHash -LiteralPath $protScript).Hash -ne (Get-FileHash -LiteralPath $PSCommandPath).Hash)) {
        Copy-Item -LiteralPath $PSCommandPath $protScript -Force
    }
}
catch {
    # 보호 폴더를 못 쓰면 로그/상태는 설치 폴더로 되돌린다 (동작은 계속)
    Write-Host "보호 폴더 준비 실패, 설치 폴더를 사용합니다: $($_.Exception.Message)" -ForegroundColor Yellow
    $LogPath = Join-Path $DataBase 'WifiRoute.log'; $StatePath = Join-Path $DataBase 'WifiRoute.state.json'
}

# ── 로그 ────────────────────────────────────────────────────
function Write-Log {
    param([string]$Message)
    $line = "[{0}] {1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Message
    # 로그가 1MB를 넘으면 뒤쪽 약 200KB만 남긴다
    try {
        $fi = Get-Item -LiteralPath $LogPath -ErrorAction SilentlyContinue
        if ($fi -and $fi.Length -gt 1MB) {
            $tail = @(Get-Content -LiteralPath $LogPath -Tail 2000 -Encoding UTF8)
            Set-Content -LiteralPath $LogPath -Value $tail -Encoding UTF8
        }
    } catch { }
    Add-Content -Path $LogPath -Value $line -Encoding UTF8
    Write-Host $Message
}

# ── 설정 파일 (목적지 -> 인터페이스 규칙) ───────────────────────
function Get-Config {
    if (Test-Path $ConfigPath) {
        $raw = Get-Content $ConfigPath -Raw -Encoding UTF8
        if ([string]::IsNullOrWhiteSpace($raw)) { return @() }
        $parsed = $raw | ConvertFrom-Json
        return @($parsed)
    }
    return @()
}

function Save-Config {
    param($ConfigList)
    # -AsArray는 PowerShell 7+ 전용이라 Windows PowerShell 5.1에서는 실패한다.
    # -InputObject로 배열을 통째로 넘기면 5.1에서도 항상 JSON 배열([...])로 직렬화된다.
    # 쓰는 도중 끊겨도 기존 파일이 깨지지 않게: 임시 파일에 쓰고 교체하며, 직전 내용은 .bak으로 남긴다
    $tmp = "$ConfigPath.tmp"
    ConvertTo-Json -InputObject @($ConfigList) -Depth 5 | Set-Content -Path $tmp -Encoding UTF8
    if (Test-Path -LiteralPath $ConfigPath) { Copy-Item -LiteralPath $ConfigPath "$ConfigPath.bak" -Force }
    Move-Item -LiteralPath $tmp $ConfigPath -Force
}

# ── 기본(디폴트) 인터페이스 고정 ─────────────────────────────
# 목적지별 규칙과는 별개로, "이 인터페이스가 항상 시스템 기본 경로가 되게"
# 강제하는 설정. Windows는 재연결/재부팅 시 인터페이스 메트릭을 자동으로
# 다시 매길 수 있어서, 동기화 때마다 원하는 인터페이스의 메트릭을 다른
# 활성 인터페이스보다 낮게(=우선순위 높게) 재설정한다.
function Get-DefaultPreference {
    if (Test-Path $DefaultPath) {
        $raw = Get-Content $DefaultPath -Raw -Encoding UTF8
        if ([string]::IsNullOrWhiteSpace($raw)) { return $null }
        return $raw | ConvertFrom-Json
    }
    return $null
}

function Save-DefaultPreference {
    param($Pref)
    if ($null -eq $Pref) {
        if (Test-Path $DefaultPath) { Remove-Item $DefaultPath -Force }
        return
    }
    $Pref | ConvertTo-Json -Depth 3 | Set-Content -Path $DefaultPath -Encoding UTF8
}

# 어댑터 이름(Wi-Fi 4, Wi-Fi 8 등)은 재연결 시 바뀔 수 있으므로,
# default.json에 InterfaceDescription이 있으면 장치 설명으로 현재 이름을 찾는다.
function Resolve-DefaultAlias {
    param($Pref)
    if ($Pref.InterfaceDescription) {
        $a = Get-NetAdapter -ErrorAction SilentlyContinue |
            Where-Object { $_.InterfaceDescription -like "*$($Pref.InterfaceDescription)*" } |
            Sort-Object { $_.Status -ne 'Up' } | Select-Object -First 1
        if ($a) { return $a.Name }
    }
    return $Pref.InterfaceAlias
}

function Set-DefaultInterfacePreference {
    $pref = Get-DefaultPreference
    if (-not $pref) { return }
    $pref.InterfaceAlias = Resolve-DefaultAlias $pref

    $active = @(Get-ActiveInterfaces)
    $preferred = $active | Where-Object { $_.InterfaceAlias -eq $pref.InterfaceAlias } | Select-Object -First 1
    if (-not $preferred) {
        Write-Log "건너뜀(기본 인터페이스): '$($pref.InterfaceAlias)'가 현재 비활성 상태"
        return
    }

    $desiredLow  = if ($pref.DefaultMetric) { $pref.DefaultMetric } else { 10 }
    $desiredHigh = if ($pref.OtherMetric) { $pref.OtherMetric } else { 50 }
    $changed = $false

    foreach ($ifc in $active) {
        $target = if ($ifc.InterfaceAlias -eq $pref.InterfaceAlias) { $desiredLow } else { $desiredHigh }
        $current = (Get-NetIPInterface -InterfaceIndex $ifc.InterfaceIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue).InterfaceMetric
        if ($current -ne $target) {
            Set-NetIPInterface -InterfaceIndex $ifc.InterfaceIndex -InterfaceMetric $target -ErrorAction SilentlyContinue
            $changed = $true
        }
    }

    if ($changed) {
        Write-Log "기본 인터페이스 갱신: '$($pref.InterfaceAlias)' 우선(메트릭 $desiredLow), 나머지 메트릭 $desiredHigh"
    }
}

# ── 공용 함수 ────────────────────────────────────────────────
# Get-NetIPConfiguration은 한 번에 수 초가 걸린다. 동기화는 규칙마다 이 목록이 필요하므로 한 번 읽은 결과를 잠시 재사용한다
# (규칙 수만큼 반복 조회하면 동기화가 수 분 걸리고 그동안 시스템이 계속 바빠진다).
$script:ActiveCache = $null
$script:ActiveCacheAt = [datetime]::MinValue
$ActiveCacheSeconds = 60
function Get-ActiveInterfaces {
    if ($script:ActiveCache -and ((Get-Date) - $script:ActiveCacheAt).TotalSeconds -lt $ActiveCacheSeconds) { return @($script:ActiveCache) }
    $list = @(Get-NetIPConfiguration | Where-Object {
        $_.NetAdapter.Status -eq 'Up' -and $_.IPv4DefaultGateway
    } | ForEach-Object {
        [PSCustomObject]@{
            InterfaceAlias = $_.InterfaceAlias
            InterfaceIndex = $_.InterfaceIndex
            IP             = $_.IPv4Address.IPAddress
            Gateway        = $_.IPv4DefaultGateway.NextHop
        }
    })
    $script:ActiveCache = $list
    $script:ActiveCacheAt = Get-Date
    return $list
}

function Resolve-Target {
    param([string]$Target)
    if ($Target -as [ipaddress]) { return $Target }
    try {
        $resolved = Resolve-DnsName -Name $Target -Type A -ErrorAction Stop |
            Where-Object { $_.Type -eq 'A' } | Select-Object -First 1
        return $resolved.IPAddress
    }
    catch {
        return $null
    }
}

# 지정한 DNS 서버(없으면 시스템 기본)로 A 레코드(IPv4)를 "모두" 조회한다. 실패하면 빈 배열.
# 같은 도메인이 여러 IP를 순서만 바꿔 돌려주는 서비스(Notion 등)는 첫 번째 하나만 쓰면 나머지가 규칙 밖으로 나간다.
function Resolve-TargetAll {
    param([string]$Target, [string]$DnsServer)
    if ($Target -as [ipaddress]) { return @($Target) }
    try {
        $p = @{ Name = $Target; Type = 'A'; ErrorAction = 'Stop' }
        if ($DnsServer) { $p.Server = $DnsServer; $p.DnsOnly = $true }
        $recs = @(Resolve-DnsName @p | Where-Object { $_.Type -eq 'A' } | ForEach-Object { $_.IPAddress })
        return @($recs | Select-Object -Unique)
    }
    catch { return @() }
}

# 규칙 항목의 선택 필드(Dns, AllRecords)는 예전 설정 파일에 없을 수 있다.
function Get-EntryProp {
    param($Entry, [string]$Name, $Default = $null)
    $p = $Entry.PSObject.Properties[$Name]
    if ($p -and $null -ne $p.Value -and "$($p.Value)" -ne '') { return $p.Value }
    return $Default
}

# 규칙 하나가 라우트로 만들어야 할 IP 목록. IP 규칙이면 그 IP 하나, 도메인이면 DNS 조회 결과(기본: 전체, 최대 32개).
function Get-EntryIps {
    param($Entry)
    if ($Entry.Target -eq $CloudFrontKey) { return @(Get-CloudFrontRanges) }
    if ($Entry.Target -as [ipaddress]) { return @([string]$Entry.Target) }
    $ips = @(Resolve-TargetAll -Target $Entry.Target -DnsServer ([string](Get-EntryProp $Entry 'Dns' '')))
    if ($ips.Count -eq 0) { return @() }
    if (-not [bool](Get-EntryProp $Entry 'AllRecords' $true)) { return @($ips[0]) }
    return @($ips | Select-Object -First 32)
}

# ── 규칙별 마지막 IP 목록(상태 파일): IP가 바뀐 서비스의 옛 라우트를 정리하기 위해 기억해 둔다 ──
function Get-RouteState {
    $h = @{}
    if (Test-Path $StatePath) {
        try {
            $raw = Get-Content $StatePath -Raw -Encoding UTF8
            if (-not [string]::IsNullOrWhiteSpace($raw)) {
                foreach ($p in ($raw | ConvertFrom-Json).PSObject.Properties) { $h[$p.Name] = @($p.Value) }
            }
        }
        catch { }
    }
    return $h
}

function Save-RouteState {
    param($State)
    $o = [ordered]@{}
    foreach ($k in $State.Keys) { $o[$k] = @($State[$k]) }
    ConvertTo-Json -InputObject $o -Depth 3 | Set-Content -Path $StatePath -Encoding UTF8
}

# ── IP 유지: CDN처럼 DNS 응답의 IP가 몇 분마다 바뀌는 서비스(Slack 등)는 한 번 본 IP를 일정 시간 라우트에 남긴다 ──
$SeenPath      = Join-Path (Split-Path -Parent $StatePath) 'WifiRoute.seen.json'   # 상태 파일과 같은 보호 폴더. 규칙별 { IP: 마지막으로 DNS에서 본 시각(UTC) }
$KeepHours     = 12
$MaxIpsPerRule = 64

# ── AWS CloudFront 대역 규칙: 목적지 이름 'cloudfront-ranges.aws'는 AWS가 공개한 CloudFront IPv4 대역(CIDR) 전체를 뜻한다 ──
# Slack 등 CloudFront 뒤에 있는 서비스는 IP가 계속 바뀌므로, 개별 IP 대신 대역 전체를 지정한 인터페이스로 보낸다.
$CloudFrontKey         = 'cloudfront-ranges.aws'
$CloudFrontCache       = Join-Path (Split-Path -Parent $StatePath) 'aws-cloudfront.json'
$CloudFrontMaxAgeHours = 24

# 상태/라우트에 쓰는 값: IP면 /32, 이미 CIDR이면 그대로
function ConvertTo-Prefix {
    param([string]$Value)
    if ($Value -match '/') { return $Value }
    return "$Value/32"
}

function ConvertTo-IpNumber {
    param([string]$Ip)
    $b = ([ipaddress]$Ip).GetAddressBytes()
    return ([long]$b[0] * 16777216) + ([long]$b[1] * 65536) + ([long]$b[2] * 256) + [long]$b[3]
}

function Test-CidrContains {
    param([string]$Cidr, [string]$Ip)
    $p = $Cidr -split '/'
    $net = ConvertTo-IpNumber $p[0]
    $size = [math]::Pow(2, 32 - [int]$p[1])
    $n = ConvertTo-IpNumber $Ip
    return ($n -ge $net -and $n -lt ($net + $size))
}

# 대역에 이 PC의 주소/게이트웨이/DNS가 들어 있으면 그 라우트가 로컬 통신을 가로챌 수 있어 제외한다
function Get-LocalIpv4Addresses {
    $list = @()
    $list += @(Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue | ForEach-Object { $_.IPAddress })
    $list += @(Get-NetRoute -AddressFamily IPv4 -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue | ForEach-Object { $_.NextHop })
    $list += @(Get-DnsClientServerAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue | ForEach-Object { $_.ServerAddresses })
    return @($list | Where-Object { $_ -and ($_ -as [ipaddress]) -and $_ -ne '0.0.0.0' } | Select-Object -Unique)
}

function Get-CloudFrontRanges {
    $prefixes = @()
    $fresh = (Test-Path $CloudFrontCache) -and (((Get-Date) - (Get-Item $CloudFrontCache).LastWriteTime).TotalHours -lt $CloudFrontMaxAgeHours)
    if ($fresh) {
        try { $prefixes = @(Get-Content $CloudFrontCache -Raw -Encoding UTF8 | ConvertFrom-Json) } catch { $prefixes = @() }
    }
    if ($prefixes.Count -eq 0) {
        try {
            [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
            $web = Invoke-WebRequest -Uri 'https://ip-ranges.amazonaws.com/ip-ranges.json' -UseBasicParsing -TimeoutSec 60 -ErrorAction Stop
            # 파일이 2MB를 넘어 Invoke-RestMethod/ConvertFrom-Json 기본 한도에 걸릴 수 있어 직접 파싱한다
            Add-Type -AssemblyName System.Web.Extensions
            $js = New-Object System.Web.Script.Serialization.JavaScriptSerializer
            $js.MaxJsonLength = [int]::MaxValue
            $doc = $js.DeserializeObject($web.Content)
            $prefixes = @($doc['prefixes'] | Where-Object { $_['service'] -eq 'CLOUDFRONT' -and $_['ip_prefix'] } | ForEach-Object { [string]$_['ip_prefix'] })
            if ($prefixes.Count -lt 20) { throw "CloudFront 대역이 비정상적으로 적음($($prefixes.Count)개)" }
            ConvertTo-Json -InputObject @($prefixes) | Set-Content -Path $CloudFrontCache -Encoding UTF8
            Write-Log "CloudFront IP 대역 갱신: $($prefixes.Count)개"
        }
        catch {
            Write-Log "실패: CloudFront IP 대역 다운로드 ($($_.Exception.Message)) - 저장된 목록 사용"
            $prefixes = @()
            if (Test-Path $CloudFrontCache) {
                try { $prefixes = @(Get-Content $CloudFrontCache -Raw -Encoding UTF8 | ConvertFrom-Json) } catch { $prefixes = @() }
            }
        }
    }
    if ($prefixes.Count -eq 0) { return @() }

    $local = Get-LocalIpv4Addresses
    $out = @()
    foreach ($c in ($prefixes | Select-Object -Unique)) {
        $parts = ([string]$c) -split '/'
        if ($parts.Count -ne 2 -or $parts[1] -notmatch '^\d{1,2}$') { continue }
        $len = [int]$parts[1]
        if ($len -lt 8 -or $len -gt 32) { continue }
        try { [void][ipaddress]$parts[0] } catch { continue }
        $hit = $false
        foreach ($ip in $local) { if (Test-CidrContains -Cidr $c -Ip $ip) { $hit = $true; break } }
        if ($hit) { Write-Log "건너뜀: CloudFront 대역 $c 에 이 PC의 주소/게이트웨이/DNS가 포함됨"; continue }
        $out += [string]$c
    }
    return $out
}

function Get-SeenTable {
    $h = @{}
    if (Test-Path $SeenPath) {
        try {
            foreach ($p in (Get-Content $SeenPath -Raw -Encoding UTF8 | ConvertFrom-Json).PSObject.Properties) {
                $ips = @{}
                foreach ($q in $p.Value.PSObject.Properties) { $ips[$q.Name] = [string]$q.Value }
                $h[$p.Name] = $ips
            }
        }
        catch { }
    }
    return $h
}

function Save-SeenTable {
    param($Table)
    ConvertTo-Json -InputObject $Table -Depth 4 | Set-Content -Path $SeenPath -Encoding UTF8
}

# 지금 조회된 IP + 최근 $KeepHours 시간 안에 본 IP. 지금 IP가 앞에 오고, 최대 $MaxIpsPerRule 개.
function Merge-SeenIps {
    param([string]$Target, [string[]]$Current)
    $all = Get-SeenTable
    $mine = if ($all.ContainsKey($Target)) { $all[$Target] } else { @{} }
    $now = [DateTime]::UtcNow
    foreach ($ip in $Current) { $mine[$ip] = $now.ToString('o') }
    $limit = $now.AddHours(-$KeepHours).ToString('o')
    $older = @($mine.Keys | Where-Object { $Current -notcontains $_ -and $mine[$_] -ge $limit } |
        Sort-Object { $mine[$_] } -Descending)
    $result = @(@($Current) + $older | Select-Object -First $MaxIpsPerRule)
    $kept = @{}
    foreach ($ip in $result) { $kept[$ip] = $mine[$ip] }
    $all[$Target] = $kept
    Save-SeenTable -Table $all
    return $result
}

# 다른 규칙이 쓰고 있는 IP 집합 (IP 규칙 + 다른 도메인 규칙의 기억된 IP). 이 IP의 라우트는 함부로 지우면 안 된다.
function Get-IpsInUse {
    param([string]$ExceptTarget)
    $set = @{}
    foreach ($e in @(Get-Config)) {
        if ($e.Target -ne $ExceptTarget -and ($e.Target -as [ipaddress])) { $set[[string]$e.Target] = $true }
    }
    $st = Get-RouteState
    foreach ($k in $st.Keys) {
        if ($k -ne $ExceptTarget) { foreach ($i in $st[$k]) { $set[[string]$i] = $true } }
    }
    return $set
}

function Remove-ExistingRouteQuiet {
    param([string]$Prefix)
    # 활성 스토어 + 영구 스토어 양쪽에 남아있을 수 있는 동일 목적지 라우트를
    # 모두 찾아 정리한다 (다른 인터페이스로 저장된 낡은 영구 라우트가 있으면
    # 새 라우트 추가 시 충돌해서 조용히 실패하는 원인이 되므로 반드시 필요).
    $all = @()
    $all += Get-NetRoute -DestinationPrefix $Prefix -ErrorAction SilentlyContinue
    $all += Get-NetRoute -PolicyStore PersistentStore -DestinationPrefix $Prefix -ErrorAction SilentlyContinue
    $all | Select-Object -Unique -Property InterfaceIndex | ForEach-Object {
        $alias = (Get-NetAdapter -InterfaceIndex $_.InterfaceIndex -ErrorAction SilentlyContinue).Name
        if ($alias) {
            netsh interface ipv4 delete route $Prefix $alias 2>$null | Out-Null
        }
    }
}

# 규칙 하나(목적지 -> 인터페이스)를 실제 라우트에 반영. 인터페이스의 "현재"
# 게이트웨이를 조회해서 쓰므로, 같은 인터페이스가 다른 네트워크에 붙어도 따라간다.
# netsh 실행 후 반드시 영구 스토어를 재조회해서 실제로 반영됐는지 확인한다
# (netsh는 실패해도 비영시적으로 종료 코드만으로는 알기 어려워서, 결과를 직접 검증).
function Set-RouteForEntry {
    param($Entry)

    # DNS가 일시적으로 실패해도 기존 라우트는 그대로 둔다 (지우지 않고 건너뜀)
    $ips = @(Get-EntryIps -Entry $Entry)
    if ($ips.Count -eq 0) {
        Write-Log "실패: '$($Entry.Target)' DNS 확인 불가 (건너뜀, 기존 라우트 유지)"
        return
    }

    # InterfaceAlias는 문자열 하나 또는 여러 개(배열)일 수 있다. 배열이면 앞에서부터
    # 순서대로 확인해 "현재 활성 상태인 첫 번째" 인터페이스를 사용한다 (우선순위 목록).
    $candidates = @($Entry.InterfaceAlias)
    $active = Get-ActiveInterfaces
    $ifc = $null
    foreach ($alias in $candidates) {
        $ifc = $active | Where-Object { $_.InterfaceAlias -eq $alias } | Select-Object -First 1
        if ($ifc) { break }
    }
    if (-not $ifc) {
        Write-Log "건너뜀: 인터페이스 '$($candidates -join ' / ')' 중 활성 상태인 것이 없음 ($($Entry.Target))"
        return
    }

    # 도메인 규칙(전체 추적)은 최근에 본 IP도 함께 유지한다
    $isRange = ($Entry.Target -eq $CloudFrontKey)
    if (-not $isRange -and -not ($Entry.Target -as [ipaddress]) -and [bool](Get-EntryProp $Entry 'AllRecords' $true)) {
        $ips = @(Merge-SeenIps -Target $Entry.Target -Current $ips)
    }

    # IP가 많아질 수 있으므로 라우트 테이블은 한 번만 읽는다
    $table = @{}
    foreach ($r in @(Get-NetRoute -AddressFamily IPv4 -ErrorAction SilentlyContinue)) {
        if (-not $table.ContainsKey($r.DestinationPrefix)) { $table[$r.DestinationPrefix] = $r }
    }

    $kept = 0
    foreach ($ip in $ips) {
        $prefix = ConvertTo-Prefix $ip
        $existing = $table[$prefix]
        if ($existing -and $existing.InterfaceIndex -eq $ifc.InterfaceIndex -and $existing.NextHop -eq $ifc.Gateway) {
            $kept++
            continue
        }

        # 대역 규칙은 개수가 많아 처음 한 번이 오래 걸리므로, 기존 라우트가 없으면 정리 단계를 생략한다
        if ($existing -or -not $isRange) { Remove-ExistingRouteQuiet -Prefix $prefix }
        $out = netsh interface ipv4 add route $prefix $ifc.InterfaceAlias $ifc.Gateway "metric=$($Entry.Metric)" store=persistent 2>&1

        $verify = Get-NetRoute -PolicyStore PersistentStore -DestinationPrefix $prefix -ErrorAction SilentlyContinue |
            Where-Object { $_.InterfaceIndex -eq $ifc.InterfaceIndex -and $_.NextHop -eq $ifc.Gateway }
        if ($verify) {
            Write-Log "갱신: $($Entry.Target) ($ip) -> $($ifc.InterfaceAlias) via $($ifc.Gateway)"
        }
        else {
            Write-Log "실패: $($Entry.Target) ($ip) -> $($ifc.InterfaceAlias) 라우트 추가 실패 (netsh 출력: $out)"
        }
    }
    if ($kept -gt 0) {
        $what = if ($ips.Count -eq 1) { $ips[0] } else { "$kept/$($ips.Count)개 IP" }
        Write-Log "유지: $($Entry.Target) ($what) -> $($ifc.InterfaceAlias) via $($ifc.Gateway) (변경 없음)"
    }

    # 지난번에 이 규칙으로 만들었는데 지금 DNS 결과에 없는 IP의 라우트는 정리한다(IP가 바뀌는 서비스 추적).
    # 다른 규칙이 쓰는 IP는 지우지 않는다.
    $state = Get-RouteState
    $prev = @()
    if ($state.ContainsKey($Entry.Target)) { $prev = @($state[$Entry.Target]) }
    $inUse = Get-IpsInUse -ExceptTarget $Entry.Target
    foreach ($old in $prev) {
        if ($ips -contains $old -or $inUse.ContainsKey([string]$old)) { continue }
        Remove-ExistingRouteQuiet -Prefix (ConvertTo-Prefix $old)
        Write-Log "정리: $($Entry.Target) 의 IP 목록에서 사라진 $old 라우트 제거"
    }
    $state[$Entry.Target] = @($ips)
    Save-RouteState -State $state
}

function Sync-AllRoutes {
    Set-DefaultInterfacePreference

    $cfg = @(Get-Config)
    if ($cfg.Count -eq 0) {
        Write-Log "동기화할 규칙이 없습니다."
        return
    }
    foreach ($entry in $cfg) {
        # 설정 파일은 일반 사용자도 쓸 수 있으므로, 형식이 이상한 항목은 SYSTEM 권한으로 처리하지 않는다
        if (-not (Test-SafeTarget ([string]$entry.Target))) {
            Write-Log "건너뜀: 목적지 형식이 올바르지 않은 규칙 '$($entry.Target)'"
            continue
        }
        Set-RouteForEntry -Entry $entry
    }
}

# ── 작업 스케줄러 (자동 동기화) ──────────────────────────────
function Install-AutoSync {
    # SYSTEM으로 실행되므로 일반 사용자가 못 고치는 보호 폴더의 사본을 실행한다. 규칙 파일은 설치 폴더(-DataDir)에서 읽는다.
    try { Ensure-ProtectedDir }
    catch { Write-Host "보호 폴더 준비 실패: $($_.Exception.Message)" -ForegroundColor Red; return }
    $protScript = Join-Path $ProtectedDir 'WifiRoute.ps1'
    if ($PSCommandPath -ne $protScript) { Copy-Item -LiteralPath $PSCommandPath $protScript -Force }
    $action = New-ScheduledTaskAction -Execute 'powershell.exe' `
        -Argument "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$protScript`" -Sync -DataDir `"$DataBase`""

    $triggerRepeat = New-ScheduledTaskTrigger -Once -At (Get-Date) `
        -RepetitionInterval (New-TimeSpan -Minutes 2) -RepetitionDuration (New-TimeSpan -Days 3650)
    $triggerLogon  = New-ScheduledTaskTrigger -AtLogOn
    $triggerBoot   = New-ScheduledTaskTrigger -AtStartup

    $principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
    $settings  = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
        -StartWhenAvailable -MultipleInstances IgnoreNew

    try {
        Register-ScheduledTask -TaskName $TaskName -Action $action `
            -Trigger @($triggerRepeat, $triggerLogon, $triggerBoot) `
            -Principal $principal -Settings $settings `
            -Description '무선랜 정책 라우팅 게이트웨이 자동 동기화 (WifiRoute.ps1 -Sync)' -Force -ErrorAction Stop | Out-Null
    }
    catch {
        Write-Host "자동 동기화 작업 등록 실패: $($_.Exception.Message)" -ForegroundColor Red
        return
    }

    if (Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue) {
        Write-Host "자동 동기화 작업 등록 완료: '$TaskName' (2분마다 + 로그온/부팅 시 실행)" -ForegroundColor Green
    }
    else {
        Write-Host "자동 동기화 작업 등록 실패: 등록 후 확인되지 않음" -ForegroundColor Red
    }
}

function Uninstall-AutoSync {
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction SilentlyContinue
    # 작업이 사라졌으니 보호 폴더의 스크립트 사본도 지운다 (로그/상태는 남김)
    Remove-Item -LiteralPath (Join-Path $ProtectedDir 'WifiRoute.ps1') -Force -ErrorAction SilentlyContinue
    if (-not (Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue)) {
        Write-Host "자동 동기화 작업 제거 완료: '$TaskName'" -ForegroundColor Green
    }
    else {
        Write-Host "자동 동기화 작업 제거 실패" -ForegroundColor Red
    }
}

# ── 메뉴 기능 ────────────────────────────────────────────────
function Show-Status {
    Write-Host "`n===== 네트워크 인터페이스 현황 =====" -ForegroundColor Cyan
    Get-ActiveInterfaces | Format-Table InterfaceAlias, InterfaceIndex, IP, Gateway -AutoSize

    Write-Host "===== 등록된 목적지 규칙 =====" -ForegroundColor Cyan
    $cfg = @(Get-Config)
    if ($cfg.Count -eq 0) {
        Write-Host "(없음)`n"
    }
    else {
        foreach ($e in $cfg) {
            $ips = @(Get-EntryIps -Entry $e)
            $candidates = @($e.InterfaceAlias)
            $line = "  $($e.Target)"
            $d = Get-EntryProp $e 'Dns' ''
            if ($d) { $line += " [DNS $d]" }
            if ($ips.Count -gt 0 -and $ips.Count -le 4) { $line += " (" + ($ips -join ', ') + ")" }
            elseif ($ips.Count -gt 4) { $line += " ($($ips.Count)개 IP)" }
            $line += " -> $($candidates -join ' / ') (metric $($e.Metric))"

            if ($ips.Count -gt 0) {
                $bad = @(); $okAlias = $null
                foreach ($ip in $ips) {
                    $r = Get-NetRoute -DestinationPrefix (ConvertTo-Prefix $ip) -ErrorAction SilentlyContinue | Select-Object -First 1
                    if (-not $r) { $bad += "$ip 라우트 없음"; continue }
                    $alias = (Get-NetAdapter -InterfaceIndex $r.InterfaceIndex -ErrorAction SilentlyContinue).Name
                    if ($candidates -contains $alias) { $okAlias = $alias } else { $bad += "$ip -> $alias" }
                }
                if ($bad.Count -eq 0) {
                    Write-Host "$line  [정상, 현재 '$okAlias' 경유, IP $($ips.Count)개]" -ForegroundColor Green
                }
                else {
                    Write-Host "$line  [문제 $($bad.Count)건: $($bad -join '; ')]" -ForegroundColor Red
                }
            }
            else {
                Write-Host "$line  [DNS 확인 실패]" -ForegroundColor Red
            }
        }
    }

    Write-Host "`n===== 기본(디폴트) 인터페이스 고정 =====" -ForegroundColor Cyan
    $pref = Get-DefaultPreference
    if ($pref) {
        $pref.InterfaceAlias = Resolve-DefaultAlias $pref
        # 실제 우선순위는 라우트별 RouteMetric과 인터페이스의 InterfaceMetric의 합으로
        # 정해지므로, RouteMetric만으로 비교하면 안 된다 (합산값이 가장 작은 것이 우선).
        $actualDefault = Get-NetRoute -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue | ForEach-Object {
            $ifMetric = (Get-NetIPInterface -InterfaceIndex $_.InterfaceIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue).InterfaceMetric
            [PSCustomObject]@{ Route = $_; Effective = $_.RouteMetric + $ifMetric }
        } | Sort-Object Effective | Select-Object -First 1 -ExpandProperty Route
        $actualAlias = if ($actualDefault) { (Get-NetAdapter -InterfaceIndex $actualDefault.InterfaceIndex -ErrorAction SilentlyContinue).Name } else { $null }
        if ($actualAlias -eq $pref.InterfaceAlias) {
            Write-Host "  설정값: '$($pref.InterfaceAlias)' 우선  [정상, 실제 기본 경로도 '$actualAlias']" -ForegroundColor Green
        }
        else {
            Write-Host "  설정값: '$($pref.InterfaceAlias)' 우선  [불일치! 실제 기본 경로: $actualAlias]" -ForegroundColor Red
        }
    }
    else {
        Write-Host "  (설정 안 됨 - Windows 자동 메트릭 사용 중)"
    }

    $task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    Write-Host "`n자동 동기화 작업: $(if ($task) { "설치됨 (상태: $($task.State))" } else { '설치 안 됨' })"

    if (Test-Path $LogPath) {
        Write-Host "`n===== 최근 동기화 로그 (최대 10줄) =====" -ForegroundColor Cyan
        Get-Content $LogPath -Tail 10
    }
}

function Add-RouteEntry {
    param([string]$TargetIn, [string]$InterfaceIn, [int]$MetricIn = 1, [string]$DnsIn, [bool]$AllRecordsIn = $true)

    if (-not $TargetIn) {
        $TargetIn = Read-Host "`n라우팅할 목적지 (도메인 또는 IP)를 입력하세요"
    }
    if ([string]::IsNullOrWhiteSpace($TargetIn)) { Write-Host "입력이 없어 취소합니다." -ForegroundColor Red; return }

    $probe = [PSCustomObject]@{ Target = $TargetIn; Dns = $DnsIn; AllRecords = $AllRecordsIn }
    $ips = @(Get-EntryIps -Entry $probe)
    if ($ips.Count -eq 0) { Write-Host "DNS 확인 실패: $TargetIn" -ForegroundColor Red; return }
    $dnsNote = if ($DnsIn) { " (DNS $DnsIn)" } else { '' }
    Write-Host "목적지 IP$dnsNote : $($ips -join ', ')"

    # 여러 인터페이스 중 "먼저 연결되는 것" 우선순위 목록으로 등록할 수 있도록,
    # 지금 당장 활성 상태가 아닌 인터페이스도 고를 수 있게 전체 어댑터를 보여준다.
    $allAdapters = @(Get-NetAdapter | Sort-Object ifIndex)
    if ($allAdapters.Count -eq 0) { Write-Host "사용 가능한 인터페이스가 없습니다." -ForegroundColor Red; return }

    $chosenAliases = @()
    if ($InterfaceIn) {
        $chosenAliases = @($InterfaceIn -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
        foreach ($a in $chosenAliases) {
            if (-not (Get-NetAdapter -Name $a -ErrorAction SilentlyContinue)) {
                Write-Host "인터페이스 '$a'를 찾을 수 없습니다." -ForegroundColor Red; return
            }
        }
    }
    else {
        Write-Host "`n사용 가능한 인터페이스 (지금 비활성 상태라도 나중에 연결될 예비용으로 선택 가능):"
        for ($i = 0; $i -lt $allAdapters.Count; $i++) {
            Write-Host "  [$i] $($allAdapters[$i].Name)  ($($allAdapters[$i].InterfaceDescription), 상태: $($allAdapters[$i].Status))"
        }
        $sel = Read-Host "`n사용할 인터페이스 번호 선택 (여러 개는 쉼표로 구분, 예: 0,2 - 앞쪽이 우선순위 높음)"
        $indices = @($sel -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
        foreach ($idx in $indices) {
            if ($idx -notmatch '^\d+$' -or [int]$idx -ge $allAdapters.Count) {
                Write-Host "잘못된 선택입니다: $idx" -ForegroundColor Red; return
            }
            $chosenAliases += $allAdapters[[int]$idx].Name
        }
    }

    if ($chosenAliases.Count -eq 0) { Write-Host "인터페이스 선택이 없어 취소합니다." -ForegroundColor Red; return }

    if (-not $PSBoundParameters.ContainsKey('MetricIn') -and -not $Metric) {
        $metricInput = Read-Host "라우트 메트릭 (기본값 1, 그냥 Enter 가능)"
        $MetricIn = if ($metricInput -match '^\d+$') { [int]$metricInput } else { 1 }
    }

    $entry = [PSCustomObject]@{
        Target         = $TargetIn
        InterfaceAlias = if ($chosenAliases.Count -eq 1) { $chosenAliases[0] } else { $chosenAliases }
        Metric         = $MetricIn
    }
    # 도메인 규칙에만 DNS 서버/전체 조회 옵션을 저장 (IP 규칙에는 의미 없음)
    if (-not ($TargetIn -as [ipaddress])) {
        if ($DnsIn) { $entry | Add-Member -NotePropertyName Dns -NotePropertyValue $DnsIn }
        $entry | Add-Member -NotePropertyName AllRecords -NotePropertyValue $AllRecordsIn
    }
    Set-RouteForEntry -Entry $entry

    $cfg = @(Get-Config | Where-Object { $_.Target -ne $TargetIn })
    $cfg += $entry
    Save-Config -ConfigList $cfg

    Write-Host "규칙 저장 완료: $TargetIn -> $($chosenAliases -join ' / ') (앞으로 네트워크가 바뀌거나, 등록한 인터페이스 중 하나만 연결돼도 자동 동기화 시 그 인터페이스로 게이트웨이를 다시 찾습니다)" -ForegroundColor Green
}

function Remove-RouteEntry {
    param([string]$TargetIn)

    $cfg = @(Get-Config)
    if ($cfg.Count -eq 0) { Write-Host "`n삭제할 규칙이 없습니다." -ForegroundColor Yellow; return }

    $target = $null
    if ($TargetIn) {
        $target = $cfg | Where-Object { $_.Target -eq $TargetIn } | Select-Object -First 1
        if (-not $target) { Write-Host "규칙 '$TargetIn'을 찾을 수 없습니다." -ForegroundColor Red; return }
    }
    else {
        Write-Host "`n등록된 규칙:"
        for ($i = 0; $i -lt $cfg.Count; $i++) {
            Write-Host "  [$i] $($cfg[$i].Target) -> $($cfg[$i].InterfaceAlias) (metric $($cfg[$i].Metric))"
        }
        $sel = Read-Host "`n삭제할 번호 선택"
        if ($sel -notmatch '^\d+$' -or [int]$sel -ge $cfg.Count) {
            Write-Host "잘못된 선택입니다." -ForegroundColor Red; return
        }
        $target = $cfg[[int]$sel]
    }

    # 이 규칙으로 만든 모든 IP(기억해 둔 목록 + 지금 조회되는 IP)의 라우트를 제거한다.
    # 다른 규칙이 쓰는 IP는 남겨 둔다.
    $state = Get-RouteState
    $toRemove = @()
    if ($state.ContainsKey($target.Target)) { $toRemove += @($state[$target.Target]) }
    $toRemove += @(Get-EntryIps -Entry $target)
    $inUse = Get-IpsInUse -ExceptTarget $target.Target
    foreach ($ip in ($toRemove | Select-Object -Unique)) {
        if (-not $inUse.ContainsKey([string]$ip)) { Remove-ExistingRouteQuiet -Prefix (ConvertTo-Prefix $ip) }
    }
    $state.Remove($target.Target)
    Save-RouteState -State $state
    $seen = Get-SeenTable
    $seen.Remove([string]$target.Target)
    Save-SeenTable -Table $seen

    $newCfg = @($cfg | Where-Object { $_.Target -ne $target.Target })
    Save-Config -ConfigList $newCfg

    Write-Host "삭제 완료: $($target.Target)" -ForegroundColor Green
}

# ── 비대화형 실행 (스크립트/작업 스케줄러용) ────────────────────
if ($Sync) {
    Write-Log "===== 동기화 시작 ====="
    Sync-AllRoutes
    Write-Log "===== 동기화 종료 ====="
    exit
}
if ($Status) { Show-Status; exit }
if ($InstallTask) { Install-AutoSync; exit }
if ($UninstallTask) { Uninstall-AutoSync; exit }
if ($AddTarget) {
    # 쉼표로 여러 목적지를 한 번에 추가할 수 있다 (관리자 권한 확인 한 번으로 처리)
    # 전각 문자(１９２．１６８．０．１)·마침표(。)·보이지 않는 공백은 반각으로 바꿔서 IP/도메인으로 인식되게 한다
    $AddTarget = $AddTarget.Normalize([Text.NormalizationForm]::FormKC).Replace([string][char]0x3002, '.')
    foreach ($t in @($AddTarget -split ',' | ForEach-Object { ($_ -replace '[​-‍﻿]', '').Trim() } | Where-Object { $_ })) {
        if (-not (Test-SafeTarget $t)) { Write-Host "목적지 형식이 올바르지 않아 건너뜁니다: $t" -ForegroundColor Red; continue }
        Add-RouteEntry -TargetIn $t -InterfaceIn $Interface -MetricIn $Metric -DnsIn $Dns -AllRecordsIn (-not $FirstOnly)
    }
    exit
}
if ($RemoveTarget) { Remove-RouteEntry -TargetIn $RemoveTarget; exit }
if ($ImportRules) {
    # 내보낸 규칙 파일을 불러온다. merge: 같은 목적지는 덮어쓰고 나머지는 유지 / replace: 파일에 없는 기존 규칙은 라우트까지 삭제
    if (-not (Test-Path -LiteralPath $ImportRules)) { Write-Host "파일을 찾을 수 없습니다: $ImportRules" -ForegroundColor Red; exit }
    try { $incoming = @(Get-Content -LiteralPath $ImportRules -Raw -Encoding UTF8 | ConvertFrom-Json) }
    catch { Write-Host "규칙 파일을 읽을 수 없습니다: $($_.Exception.Message)" -ForegroundColor Red; exit }

    $byTarget = [ordered]@{}   # 같은 목적지가 여러 번 있으면 마지막 것이 이긴다
    foreach ($e in $incoming) {
        $t = ([string]$e.Target).Normalize([Text.NormalizationForm]::FormKC).Trim()
        if (-not $t -or -not $e.InterfaceAlias) { continue }
        # 불러온 파일도 사용자가 만든 것이므로 직접 추가할 때와 같은 기준으로 검사한다
        if (-not (Test-SafeTarget $t)) { Write-Host "목적지 형식이 올바르지 않아 건너뜁니다: $t" -ForegroundColor Red; continue }
        $badAlias = @($e.InterfaceAlias | Where-Object { ([string]$_) -match '["\x00-\x1f]' })
        if ($badAlias.Count -gt 0) { Write-Host "인터페이스 이름에 잘못된 문자가 있어 건너뜁니다: $t" -ForegroundColor Red; continue }
        if ($e.Dns) {
            $ip = $null
            if (-not [ipaddress]::TryParse(([string]$e.Dns).Trim(), [ref]$ip) -or $ip.AddressFamily -ne 'InterNetwork') { Write-Host "DNS 서버가 IPv4가 아니라 건너뜁니다: $t" -ForegroundColor Red; continue }
        }
        $n = [PSCustomObject]@{ Target = $t; InterfaceAlias = $e.InterfaceAlias; Metric = $(if ($null -ne $e.Metric) { [int]$e.Metric } else { 1 }) }
        if ($e.Dns) { $n | Add-Member -NotePropertyName Dns -NotePropertyValue ([string]$e.Dns) }
        if ($null -ne $e.AllRecords) { $n | Add-Member -NotePropertyName AllRecords -NotePropertyValue ([bool]$e.AllRecords) }
        $byTarget[$t] = $n
    }
    if ($byTarget.Count -eq 0) { Write-Host "불러올 규칙이 없습니다." -ForegroundColor Yellow; exit }

    if ($ImportMode -eq 'replace') {
        foreach ($old in @(Get-Config)) {
            if (-not $byTarget.Contains([string]$old.Target)) { Remove-RouteEntry -TargetIn ([string]$old.Target) }
        }
    }
    $cfg = @(Get-Config | Where-Object { -not $byTarget.Contains([string]$_.Target) })
    $cfg += @($byTarget.Values)
    Save-Config -ConfigList $cfg

    # 이 PC에 없는 인터페이스 이름은 경고만 한다 (연결되면 동기화 때 적용, 규칙 탭에서 변경 가능)
    $missing = @()
    foreach ($e in $byTarget.Values) {
        foreach ($a in @($e.InterfaceAlias)) {
            if (-not (Get-NetAdapter -Name $a -ErrorAction SilentlyContinue) -and $missing -notcontains $a) { $missing += $a }
        }
    }
    if ($missing.Count -gt 0) { Write-Host "이 PC에 없는 인터페이스: $($missing -join ', ') (규칙은 저장됨, 규칙 탭에서 변경하세요)" -ForegroundColor Yellow }

    Write-Log "규칙 불러오기($ImportMode): $($byTarget.Count)개"
    Sync-AllRoutes
    Write-Host "규칙 $($byTarget.Count)개 불러오기 완료 ($ImportMode)" -ForegroundColor Green
    exit
}
if ($SetRuleInterface) {
    # 규칙 하나(목적지)의 인터페이스만 -Interface 로 교체하고 바로 동기화한다
    $names = @($Interface -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    if ($names.Count -eq 0) { Write-Host "-Interface 가 필요합니다." -ForegroundColor Red; exit }
    foreach ($n in $names) {
        if (-not (Get-NetAdapter -Name $n -ErrorAction SilentlyContinue)) {
            Write-Host "인터페이스 '$n'를 찾을 수 없습니다." -ForegroundColor Red; exit
        }
    }
    $cfg = @(Get-Config)
    $wanted = @($SetRuleInterface -split '\|' | ForEach-Object { $_.Trim() } | Where-Object { $_ })   # '|' 로 여러 규칙 지정
    $hit = @($cfg | Where-Object { $wanted -contains $_.Target })
    if ($hit.Count -eq 0) { Write-Host "규칙 '$SetRuleInterface'를 찾을 수 없습니다." -ForegroundColor Red; exit }
    foreach ($c in $hit) { $c.InterfaceAlias = if ($names.Count -eq 1) { $names[0] } else { $names } }
    Save-Config -ConfigList $cfg
    Write-Log "규칙 '$SetRuleInterface' 인터페이스 변경: $($names -join ' / ')"
    Sync-AllRoutes
    Write-Host "규칙 '$SetRuleInterface' -> $($names -join ' / ') 변경 완료" -ForegroundColor Green
    exit
}
if ($MoveAllTo) {
    # 저장된 모든 규칙의 인터페이스를 지정한 하나로 일괄 교체하고 바로 동기화한다
    $MoveAllTo = $MoveAllTo.Trim()
    if (-not (Get-NetAdapter -Name $MoveAllTo -ErrorAction SilentlyContinue)) {
        Write-Host "인터페이스 '$MoveAllTo'를 찾을 수 없습니다." -ForegroundColor Red; exit
    }
    $cfg = @(Get-Config)
    foreach ($c in $cfg) { $c.InterfaceAlias = $MoveAllTo }
    Save-Config -ConfigList $cfg
    Write-Log "모든 규칙($($cfg.Count)개)을 '$MoveAllTo'로 일괄 변경"
    Sync-AllRoutes
    Write-Host "규칙 $($cfg.Count)개를 '$MoveAllTo'로 일괄 변경 완료" -ForegroundColor Green
    exit
}
if ($SetDefault) {
    Save-DefaultPreference -Pref ([PSCustomObject]@{ InterfaceAlias = $SetDefault; DefaultMetric = 10; OtherMetric = 50 })
    Set-DefaultInterfacePreference
    Write-Host "기본 인터페이스 설정 완료: '$SetDefault' (동기화 때마다 최우선 유지)" -ForegroundColor Green
    exit
}
if ($ClearDefault) {
    Save-DefaultPreference -Pref $null
    Write-Host "기본 인터페이스 고정 해제 완료 (Windows 자동 메트릭으로 되돌아감)" -ForegroundColor Green
    exit
}

# ── 메인 메뉴 루프 (대화형) ───────────────────────────────────
do {
    Write-Host "`n================================" -ForegroundColor Cyan
    Write-Host "   무선랜 정책 라우팅 관리 도구" -ForegroundColor Cyan
    Write-Host "================================"
    Write-Host "1. 현황 보기"
    Write-Host "2. 라우트 추가 (목적지 -> 인터페이스)"
    Write-Host "3. 라우트 삭제"
    Write-Host "4. 자동 동기화 설치 (네트워크 바뀌어도 게이트웨이 자동 갱신)"
    Write-Host "5. 자동 동기화 제거"
    Write-Host "6. 지금 즉시 동기화 실행"
    Write-Host "7. 기본(디폴트) 인터페이스 고정 설정"
    Write-Host "8. 기본 인터페이스 고정 해제"
    Write-Host "9. 종료"
    $choice = Read-Host "`n선택"

    switch ($choice) {
        '1' { Show-Status }
        '2' { Add-RouteEntry }
        '3' { Remove-RouteEntry }
        '4' { Install-AutoSync }
        '5' { Uninstall-AutoSync }
        '6' { Sync-AllRoutes }
        '7' {
            $allAdapters = @(Get-NetAdapter | Sort-Object ifIndex)
            Write-Host "`n사용 가능한 인터페이스:"
            for ($i = 0; $i -lt $allAdapters.Count; $i++) {
                Write-Host "  [$i] $($allAdapters[$i].Name)  (상태: $($allAdapters[$i].Status))"
            }
            $sel = Read-Host "`n기본으로 고정할 인터페이스 번호"
            if ($sel -match '^\d+$' -and [int]$sel -lt $allAdapters.Count) {
                Save-DefaultPreference -Pref ([PSCustomObject]@{ InterfaceAlias = $allAdapters[[int]$sel].Name; DefaultMetric = 10; OtherMetric = 50 })
                Set-DefaultInterfacePreference
                Write-Host "기본 인터페이스 설정 완료: '$($allAdapters[[int]$sel].Name)'" -ForegroundColor Green
            }
            else {
                Write-Host "잘못된 선택입니다." -ForegroundColor Red
            }
        }
        '8' {
            Save-DefaultPreference -Pref $null
            Write-Host "기본 인터페이스 고정 해제 완료" -ForegroundColor Green
        }
        '9' { Write-Host "종료합니다." }
        default { Write-Host "잘못된 입력입니다." -ForegroundColor Red }
    }
} while ($choice -ne '9')
