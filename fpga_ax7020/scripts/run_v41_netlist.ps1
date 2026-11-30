[CmdletBinding()]
param(
    [ValidateSet('Behavioral', 'PostSynth', 'Both')][string]$Mode = 'Both',
    [ValidateSet('Tju','SourceMap')][string]$Scene = 'Tju',
    [string]$NetlistPath = '',
    [switch]$PlDebugTop,
    [switch]$PostedRowselect,
    [string]$VivadoRoot = 'E:\vivado\2025.2\Vivado'
)
# Reuse the saved OOC functional netlist. No synthesis, board access or source RTL writes.
$ErrorActionPreference = 'Stop'
$repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$outRoot = Join-Path $repoRoot 'results\full_audit\netlist_compare'
if ($Scene -eq 'SourceMap') { $outRoot = Join-Path $outRoot 'source_map' }
if ($PostedRowselect) { $outRoot = Join-Path $outRoot 'posted_rowsel' }
$runId = (Get-Date -Format 'yyyyMMdd_HHmmss') + '_' + [Guid]::NewGuid().ToString('N').Substring(0, 8)
$runRoot = Join-Path $outRoot ('runs\' + $runId)
$tb = Join-Path $repoRoot 'fpga_ax7020\sim\tb_v41_netlist.sv'
$netlist = Join-Path $repoRoot 'fpga_ax7020\vivado\THz_2X8X32\THz_2X8X32.gen\sources_1\bd\thz_system\ip\thz_system_thz_board_top_0_0\thz_system_thz_board_top_0_0_sim_netlist.v'
if ($NetlistPath) { $netlist = [IO.Path]::GetFullPath($NetlistPath) }
$bin = Join-Path $VivadoRoot 'bin'
$results = [ordered]@{}
$summary = [ordered]@{
    experiment = 'saved OOC functional netlist vs same RTL / same TJU golden through AXI P9'
    evidence_level = 'simulation only; no board access; no new synthesis'
    run_id = $runId
    clock_period_ns = 10
    source_netlist = $netlist
    source_netlist_sha256 = $null
    requested_mode = $Mode
    scene = $Scene
    deliberately_posted_rowsel = [bool]$PostedRowselect
    behavioral_parser = 'xvlog --sv --relax (existing scanner_ready declaration order warning retained)'
    results = $results
}
New-Item -ItemType Directory -Path $runRoot -Force | Out-Null

function Invoke-SimTool([string]$Tool, [string[]]$Arguments, [string]$LogName) {
    $exe = Join-Path $bin ($Tool + '.bat')
    if (!(Test-Path -LiteralPath $exe)) { throw "missing tool: $exe" }
    Write-Host ($Tool + ' ' + ($Arguments -join ' '))
    & $exe @Arguments 2>&1 | Tee-Object -FilePath $LogName
    $nativeExit = $LASTEXITCODE
    if ($nativeExit -ne 0) { throw "$Tool failed (exit=$nativeExit), see $LogName" }
}

$savedArchitecture = $env:PROCESSOR_ARCHITECTURE
try {
    # Some Codex command hosts omit this Windows variable. AMD's loader otherwise exits silently.
    if (!$env:PROCESSOR_ARCHITECTURE) {
        if (![Environment]::Is64BitProcess) { throw 'requires a 64-bit Windows PowerShell host' }
        $env:PROCESSOR_ARCHITECTURE = 'AMD64'
    }
    $summary.git_head = (& git -C $repoRoot rev-parse HEAD).Trim()
    if (Test-Path -LiteralPath $netlist) {
        $summary.source_netlist_sha256 = (Get-FileHash -LiteralPath $netlist -Algorithm SHA256).Hash
    } elseif ($Mode -ne 'Behavioral') {
        throw "missing saved netlist: $netlist"
    }
    $summary.mem_hashes = [ordered]@{}
    $summary.rtl_hashes = [ordered]@{}
    $rtl = @(
        'fpga_ax7020/rtl/thz_board_top_2x8x32.sv', 'fpga_ax7020/rtl/thz_pattern_rom.sv',
        'fpga_ax7020/rtl/thz_axi_regs_rowwin.sv', 'rtl/thz_row_scanner.sv',
        'rtl/thz_imaging_top.sv', 'rtl/thz_input_adapter.sv', 'rtl/thz_offset_calibrator.sv',
        'rtl/thz_gain_calibrator.sv', 'rtl/thz_temporal_averager.sv',
        'rtl/thz_frame_mapper.sv', 'rtl/thz_frame_buffer.sv'
    )
    foreach ($file in $rtl) {
        $summary.rtl_hashes[$file] = (Get-FileHash -LiteralPath (Join-Path $repoRoot $file) -Algorithm SHA256).Hash
    }
    $modes = if ($Mode -eq 'Both') { @('Behavioral', 'PostSynth') } else { @($Mode) }
    if ($Scene -eq 'SourceMap' -and $modes -contains 'PostSynth' -and !$NetlistPath) {
        throw 'SourceMap post-synth requires -NetlistPath to a netlist built with the source-map ROM and AUDIT_ENABLE=1'
    }
    foreach ($simMode in $modes) {
        $work = Join-Path $runRoot $simMode
        New-Item -ItemType Directory -Path $work | Out-Null
        foreach ($memName in @('pattern_tju_2x8x32.hex','dark32.hex','gain32.hex','cmap32.hex','expected_tju_512.hex')) {
            $memSource = Join-Path $repoRoot ('fpga_ax7020\mem2\' + $memName)
            if ($Scene -eq 'SourceMap') {
                $sourceName = switch ($memName) {
                    'pattern_tju_2x8x32.hex' { 'pattern_source_map.hex' }
                    'expected_tju_512.hex' { 'expected_source_map.hex' }
                    default { $memName }
                }
                $memSource = Join-Path $repoRoot ('results\full_audit\source_map\' + $sourceName)
            }
            Copy-Item -LiteralPath $memSource -Destination (Join-Path $work $memName)
            $summary.mem_hashes[$memName] = (Get-FileHash -LiteralPath $memSource -Algorithm SHA256).Hash
        }
        # Local source copies avoid Windows batch quoting failures for the repository path with spaces.
        Copy-Item -LiteralPath $tb -Destination (Join-Path $work 'tb_v41_netlist.sv')
        Push-Location $work
        try {
            $defines = @()
            if ($Scene -eq 'SourceMap') { $defines += @('--define','AUDIT_TRACE') }
            if ($PostedRowselect) { $defines += @('--define','POSTED_ROWSEL') }
            if ($simMode -eq 'PostSynth') {
                Copy-Item -LiteralPath $netlist -Destination 'saved_ooc_funcsim.v'
                if ($PlDebugTop) { $defines += @('--define','PL_DEBUG_TOP') }
                Invoke-SimTool 'xvlog' (@('--sv','--define','POST_SYNTH') + $defines + @('saved_ooc_funcsim.v','tb_v41_netlist.sv')) 'xvlog_console.log'
                Invoke-SimTool 'xelab' @('tb_v41_netlist','glbl','-L','unisims_ver','-L','unimacro_ver','-L','secureip','--snapshot','v41_netlist','--mt','off','--timescale','1ns/1ps') 'xelab_console.log'
                $alias = 'post_synth'
            } else {
                $localSources = @()
                foreach ($file in $rtl) {
                    $localName = Split-Path $file -Leaf
                    Copy-Item -LiteralPath (Join-Path $repoRoot $file) -Destination $localName
                    $localSources += $localName
                }
                Invoke-SimTool 'xvlog' (@('--sv','--relax') + $defines + $localSources + @('tb_v41_netlist.sv')) 'xvlog_console.log'
                Invoke-SimTool 'xelab' @('tb_v41_netlist','--snapshot','v41_netlist','--mt','off','--timescale','1ns/1ps') 'xelab_console.log'
                $alias = 'pre_synth'
            }
            Invoke-SimTool 'xsim' @('v41_netlist','--runall','--onerror','quit','--onfinish','quit','--log','xsim.log') 'xsim_console.log'
            if (!(Test-Path -LiteralPath 'tb_summary.json')) { throw 'simulation did not produce completion summary' }
            $result = Get-Content -LiteralPath 'tb_summary.json' -Raw | ConvertFrom-Json
            if (!$result.completed -or $result.pixel_reads -ne 2048) { throw 'simulation was incomplete' }
            $csv = @(Import-Csv -LiteralPath 'pixels.csv')
            $maxError = ($csv | ForEach-Object { [int]$_.abs_error } | Measure-Object -Maximum).Maximum
            $results[$alias] = [ordered]@{
                status = if ($result.pixel_mismatches -eq 0 -and $result.trace_mismatches -eq 0 -and $result.posted_signature_errors -eq 0) { 'PASS' } else { 'FAIL' }
                pixel_reads = $result.pixel_reads
                pixel_mismatches = $result.pixel_mismatches
                max_abs_error = $maxError
                work_dir = $work
                csv_sha256 = (Get-FileHash -LiteralPath 'pixels.csv' -Algorithm SHA256).Hash
                trace_reads = $result.trace_reads
                trace_mismatches = $result.trace_mismatches
                posted_reads = $result.posted_reads
                posted_signature_errors = $result.posted_signature_errors
                posted_gold_mismatches = $result.posted_gold_mismatches
            }
            Copy-Item -LiteralPath 'pixels.csv' -Destination (Join-Path $outRoot ($alias + '.csv'))
            Copy-Item -LiteralPath 'tb_summary.json' -Destination (Join-Path $outRoot ($alias + '_summary.json'))
            if (Test-Path -LiteralPath 'checkpoints.csv') {
                Copy-Item -LiteralPath 'checkpoints.csv' -Destination (Join-Path $outRoot ($alias + '_checkpoints.csv'))
            }
            if (Test-Path -LiteralPath 'posted_rowsel.csv') {
                Copy-Item -LiteralPath 'posted_rowsel.csv' -Destination (Join-Path $outRoot ($alias + '_posted_rowsel.csv'))
            }
        } finally { Pop-Location }
    }
    $summary.completed = $true
} catch {
    $summary.completed = $false
    $summary.failure_reason = $_.Exception.Message
    throw
} finally {
    $env:PROCESSOR_ARCHITECTURE = $savedArchitecture
    $summary | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath (Join-Path $runRoot 'summary.json') -Encoding UTF8
    Copy-Item -LiteralPath (Join-Path $runRoot 'summary.json') -Destination (Join-Path $outRoot 'summary.json')
}
Write-Host ('NETLIST EXPERIMENT COMPLETE: ' + (Join-Path $outRoot 'summary.json'))
if (@($results.Values | Where-Object { $_.status -eq 'FAIL' }).Count -gt 0) {
    throw 'NETLIST EXPERIMENT FAIL: completed simulation contains data or signature mismatches; see summary.json'
}
