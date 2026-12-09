# Install a local OpenAI-compatible speech-to-text server (Cohere Transcribe 2
# via CrispASR) on Windows, started at logon on 127.0.0.1:8179.
#
#   powershell -ExecutionPolicy Bypass -File install.ps1               # 2B model (~2.3 GB)
#   powershell -ExecutionPolicy Bypass -File install.ps1 -Model nano   # 450M model (~0.5 GB)
#   powershell -ExecutionPolicy Bypass -File install.ps1 -Cpu          # never use the NVIDIA GPU
#   powershell -ExecutionPolicy Bypass -File install.ps1 -Uninstall
param(
    [ValidateSet('2b', 'nano')] [string] $Model = '2b',
    [int] $Port = 8179,
    [switch] $Cpu,
    [switch] $Uninstall
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'  # Invoke-WebRequest is very slow with the progress bar on

$CrispasrVersion = 'v0.8.57'
$Threads = 4
$TaskName = 'cohere-stt'
$HomeDir = Join-Path $env:LOCALAPPDATA 'cohere-stt'

function Stop-Server {
    Stop-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    Get-Process crispasr -ErrorAction SilentlyContinue |
        Where-Object { $_.Path -like "$HomeDir*" } | Stop-Process -Force
}

if ($Uninstall) {
    Stop-Server
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction SilentlyContinue
    Remove-Item -Recurse -Force $HomeDir -ErrorAction SilentlyContinue
    'uninstalled'
    return
}

# Pick the build: CUDA if an NVIDIA driver is present, else CPU (AVX2 or legacy).
Add-Type -Namespace Native -Name Cpu -MemberDefinition @'
[DllImport("kernel32.dll")] public static extern bool IsProcessorFeaturePresent(uint feature);
'@
$PF_AVX2_INSTRUCTIONS_AVAILABLE = 40
if (-not $Cpu -and (Get-Command nvidia-smi -ErrorAction SilentlyContinue)) {
    $Asset = 'crispasr-windows-x86_64-cuda'
    $Sha = '4b05f79318c5938f476ff850b4493b21ea30dd1200d9fc4ff2c0a857d004df6a'
    'NVIDIA GPU found: using the CUDA build (~840 MB download)'
} elseif ([Native.Cpu]::IsProcessorFeaturePresent($PF_AVX2_INSTRUCTIONS_AVAILABLE)) {
    $Asset = 'crispasr-windows-x86_64-cpu'
    $Sha = '08beddf6eb2fed9e4c099211945e0ddb591c16b8825edee46b664a2b2d04807e'
} else {
    $Asset = 'crispasr-windows-x86_64-cpu-legacy'
    $Sha = '58bc5caa5c41ebb96d5ef6ec34777b071882e203669b501acc0d445ea3f12e01'
    'CPU without AVX2: using the legacy build (slow; consider -Model nano)'
}

if ($Model -eq '2b') {
    $GgufRepo = 'cstr/cohere-transcribe-2.0-GGUF'; $Gguf = 'cohere-transcribe-2-q8_0.gguf'
    $GgufSha = '4f9e7fa9b5af1f4f993d6984f2218ffa38502a8578dc821f99aecefbea561820'
} else {
    $GgufRepo = 'cstr/cohere-transcribe-2.0-nano-GGUF'; $Gguf = 'cohere-transcribe-2-nano-q8_0.gguf'
    $GgufSha = '190d17c4cc5eb57cea55d4b8dae41ec1c033c6f7e8a7bd1efcd526d0cc4e9037'
}

# Download unless the file already matches its sha256.
function Get-Verified([string] $Url, [string] $Dest, [string] $Sha256) {
    if ((Test-Path $Dest) -and (Get-FileHash -Algorithm SHA256 $Dest).Hash -eq $Sha256.ToUpper()) { return }
    "downloading $(Split-Path -Leaf $Dest)..."
    Invoke-WebRequest -UseBasicParsing -Uri $Url -OutFile "$Dest.part"
    if ((Get-FileHash -Algorithm SHA256 "$Dest.part").Hash -ne $Sha256.ToUpper()) {
        Remove-Item "$Dest.part"
        throw "checksum mismatch for $(Split-Path -Leaf $Dest)"
    }
    Move-Item -Force "$Dest.part" $Dest
}

foreach ($d in 'bin', 'models', 'logs', 'downloads') { New-Item -ItemType Directory -Force (Join-Path $HomeDir $d) | Out-Null }
Stop-Server

$Zip = Join-Path $HomeDir "downloads\$Asset-$CrispasrVersion.zip"
Get-Verified "https://github.com/CrispStrobe/CrispASR/releases/download/$CrispasrVersion/$Asset.zip" $Zip $Sha
Remove-Item -Recurse -Force (Join-Path $HomeDir "bin\$Asset") -ErrorAction SilentlyContinue
Expand-Archive -Force $Zip (Join-Path $HomeDir 'bin')
$Exe = Join-Path $HomeDir "bin\$Asset\crispasr.exe"
$ModelPath = Join-Path $HomeDir "models\$Gguf"
Get-Verified "https://huggingface.co/$GgufRepo/resolve/main/$Gguf" $ModelPath $GgufSha

# Clean mode drops fillers (uh/um) - what a dictation client wants.
$ServerArgs = "--server --host 127.0.0.1 --port $Port --backend cohere_v2 -m `"$ModelPath`" --transcript-mode clean -t $Threads"
if ($Cpu) { $ServerArgs += ' -ng' }

# Launcher: runs the console server without a window and keeps the task alive while it runs.
$Launcher = Join-Path $HomeDir 'run.ps1'
@"
`$p = Start-Process -FilePath '$Exe' -ArgumentList '$($ServerArgs -replace "'", "''")' -WindowStyle Hidden -PassThru ``
    -RedirectStandardOutput '$HomeDir\logs\server.out.log' -RedirectStandardError '$HomeDir\logs\server.err.log'
`$p.WaitForExit()
exit `$p.ExitCode
"@ | Set-Content -Encoding UTF8 $Launcher

$Action = New-ScheduledTaskAction -Execute 'powershell.exe' `
    -Argument "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$Launcher`""
$Trigger = New-ScheduledTaskTrigger -AtLogOn -User $env:USERNAME
$Settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
    -ExecutionTimeLimit ([TimeSpan]::Zero) -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1)
Register-ScheduledTask -TaskName $TaskName -Action $Action -Trigger $Trigger -Settings $Settings `
    -Description 'Local speech-to-text server (Cohere Transcribe 2 via CrispASR)' -Force | Out-Null
Start-ScheduledTask -TaskName $TaskName

Write-Host -NoNewline 'waiting for the server'
for ($i = 0; $i -lt 180; $i++) {
    try {
        Invoke-WebRequest -UseBasicParsing -TimeoutSec 2 "http://127.0.0.1:$Port/health" | Out-Null
        Write-Host ''
        "ready: http://127.0.0.1:$Port/v1  (any API key, model name is ignored)"
        return
    } catch { Write-Host -NoNewline '.'; Start-Sleep 1 }
}
Write-Host ''
throw "server did not come up; see $HomeDir\logs\server.err.log"
