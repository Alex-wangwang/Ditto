# Compare opt-in resize paths only on a clean disposable GitHub-hosted runner.
param([switch]$DefinitionsOnly)

$ErrorActionPreference = 'Stop'

function Get-ResizeDiagnosticProcessSnapshot {
    $rows = [Collections.Generic.List[object]]::new()
    $lookupErrors = @()
    $processes = @(Get-Process -Name Ditto -ErrorAction SilentlyContinue -ErrorVariable lookupErrors)
    foreach ($lookupError in $lookupErrors) {
        if ($lookupError.FullyQualifiedErrorId -notlike 'NoProcessFoundForGivenName,*') {
            $rows.Add([ordered]@{processId=$null;hasExited=$null;path=$null;error=$lookupError.ToString();disposed=$true;blocks=$true})
        }
    }
    foreach ($process in $processes) {
        $row = [ordered]@{processId=$null;hasExited=$null;path=$null;error=$null;disposed=$false;blocks=$true}
        try {
            $row.processId = $process.Id
            $process.Refresh()
            $row.hasExited = $process.HasExited
            if ($row.hasExited -isnot [bool]) { throw 'Process exit state was unavailable' }
            if (!$row.hasExited) {
                $row.path = $process.Path
                if (!$row.path) { throw 'Active process path was unavailable' }
            }
            $row.blocks = !$row.hasExited
        } catch { $row.error = $_.Exception.ToString() }
        finally {
            try { $process.Dispose(); $row.disposed = $true }
            catch { $row.error = "$(($row.error)) Dispose: $($_.Exception.Message)"; $row.blocks = $true }
        }
        $rows.Add($row)
    }
    return $rows.ToArray()
}

function Wait-ResizeDiagnosticProcessExit([ValidateRange(0,10000)][int]$TimeoutMs = 5000,
    [ValidateRange(1,250)][int]$PollIntervalMs = 50) {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $samples = [Collections.Generic.List[object]]::new()
    do {
        $processes = @(Get-ResizeDiagnosticProcessSnapshot)
        $samples.Add([ordered]@{elapsedMs=[long]$clock.ElapsedMilliseconds;processes=$processes})
        $active = @($processes | Where-Object {$_.blocks})
        if (@($processes | Where-Object {!$_.disposed}).Count) { break }
        if ($active.Count -eq 0) {
            return [ordered]@{passed=$true;timeoutMs=$TimeoutMs;pollIntervalMs=$PollIntervalMs;elapsedMs=[long]$clock.ElapsedMilliseconds;samples=$samples.ToArray()}
        }
        if ($clock.ElapsedMilliseconds -ge $TimeoutMs) { break }
        [int]$remaining = $TimeoutMs - [int]$clock.ElapsedMilliseconds
        Start-Sleep -Milliseconds ([math]::Max(1,[math]::Min($PollIntervalMs,$remaining)))
    } while ($true)
    return [ordered]@{passed=$false;timeoutMs=$TimeoutMs;pollIntervalMs=$PollIntervalMs;elapsedMs=[long]$clock.ElapsedMilliseconds;samples=$samples.ToArray()}
}

function Assert-ResizeDiagnosticHost {
    if ($env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted') { throw 'Expected an isolated GitHub runner for resize diagnostics' }
    $state = Wait-ResizeDiagnosticProcessExit -TimeoutMs 0
    if (!$state.passed) { throw "Expected no active or unreadable Ditto processes: $($state | ConvertTo-Json -Depth 8 -Compress)" }
    return $state
}

function Get-ResizeDiagnosticPlan {
    $descriptions = @{0='baseline with layout and paint completion telemetry'}
    foreach ($mode in 0) {
        foreach ($configuration in 'default','caption-top-native-scrollbar') {
            $radius = if ($configuration -eq 'default') { 12 } else { 24 }
            $options = if ($configuration -eq 'default') { @() } else { @('QuickPasteCornerRadius=24','CaptionPos=4','UseModernScrollBar=0','ShowScrollBar=1') }
            [ordered]@{mode=$mode;description=$descriptions[$mode];configuration=$configuration;radius=$radius;options=@($options)}
        }
    }
}

function Save-ResizeDiagnosticCheckpoint([string]$OutputRoot, $Report) {
    $Report.updatedAtUtc = [DateTime]::UtcNow.ToString('o')
    $Report | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath (Join-Path $OutputRoot 'summary.json') -Encoding utf8
}

function Invoke-ResizeDiagnosticMatrix([string]$OutputRoot) {
    $initialProcessCheck = Assert-ResizeDiagnosticHost
    $OutputRoot = [IO.Path]::GetFullPath($OutputRoot)
    New-Item -ItemType Directory -Path $OutputRoot -Force | Out-Null
    $previousProbe = $env:DITTO_QUICK_PASTE_PROBE
    $previousMode = $env:DITTO_QUICK_PASTE_RESIZE_DIAGNOSTIC
    $originalFullWindowDragging = $null
    $previousDpiContext = [IntPtr]::Zero
    $dpiChanged = $false
    $runs = [Collections.Generic.List[object]]::new()
    $processChecks = [Collections.Generic.List[object]]::new()
    $failures = [Collections.Generic.List[string]]::new()
    $portableDirectories = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $report = [ordered]@{schemaVersion=2;kind='isolated-resize-diagnostic-matrix';commit=$env:GITHUB_SHA;run=$env:GITHUB_RUN_ID;
        executableSha256=(Get-FileHash -LiteralPath 'dist/Ditto/Ditto.exe' -Algorithm SHA256).Hash.ToLowerInvariant();
        expectedScenarios=2;expectedCases=4;completedScenarios=0;completedCases=0;stage='starting';activeScenario=$null;passed=$false;
        liveDragging=[ordered]@{original=$null;enabled=$null;restored=$null;persistedToProfile=$false;broadcast=$false};
        environmentRestored=$false;dpiContextRestored=$false;failures=@();scenarios=@();updatedAtUtc=$null;
        initialProcessCheck=$initialProcessCheck;postScenarioProcessChecks=@();
        coverage='Independent temporary portable process and synthetic database for baseline mode 0 in two configurations. The earlier mode 6 baseline produced static icon black blocks and remains a failed comparison; it is not repeated in this active matrix. The existing 192-step bottom/left24 profiles, held-peak observations, native BitBlt captures and all speed/pixel/sampling gates are reused unchanged. Opt-in layout, nonclient/client paint and window-position completion telemetry is sampled before and after capture with sequence consistency and race evidence retained. Completion telemetry describes application processing and does not establish an atomic screen capture or DWM presentation. WS_EX_COMPOSITED is a controlled descendant-painting comparison, not a shipping default or an assumed nonclient repair.'}
    try {
        $env:DITTO_QUICK_PASTE_PROBE = '1'
        $previousDpiContext = [QuickPasteProbe]::SetThreadDpiAwarenessContext([IntPtr](-4))
        if ($previousDpiContext -eq [IntPtr]::Zero) { throw 'Cannot set diagnostic thread DPI context' }
        $dpiChanged = $true
        $originalFullWindowDragging = [QuickPasteProbe]::GetFullWindowDragging()
        $report.liveDragging.original = $originalFullWindowDragging
        [QuickPasteProbe]::SetFullWindowDragging($true)
        $report.liveDragging.enabled = [QuickPasteProbe]::GetFullWindowDragging()
        if (!$report.liveDragging.enabled) { throw 'Cannot enable live dragging for isolated resize diagnostics' }
        foreach ($spec in @(Get-ResizeDiagnosticPlan)) {
            $env:DITTO_QUICK_PASTE_RESIZE_DIAGNOSTIC = [string]$spec.mode
            $scenarioName = "mode-$($spec.mode)/$($spec.configuration)"
            $folder = Join-Path $OutputRoot $scenarioName
            New-Item -ItemType Directory -Path $folder -Force | Out-Null
            $script:fastResizeCases = [Collections.Generic.List[object]]::new()
            $run = [ordered]@{mode=$spec.mode;description=$spec.description;configuration=$spec.configuration;radius=$spec.radius;
                stage='started';passed=$false;failure=$null;cases=@();processEvidence=$null;caseSummary="$scenarioName/summary.json"}
            $report.activeScenario = $scenarioName
            $report.stage = 'running'
            Save-ResizeDiagnosticCheckpoint $OutputRoot $report
            try {
                [void](Test-QuickPaste $spec.configuration $spec.radius $spec.options -ResizeDiagnostic @{mode=[int]$spec.mode;outputDirectory=$folder})
                if ($script:fastResizeCases.Count -ne 2 -or @($script:fastResizeCases | Where-Object {!$_.passed}).Count) { throw 'Diagnostic scenario did not complete its two passing cases' }
                $processPath = Join-Path $folder 'process.json'
                $processEvidence = Get-Content -LiteralPath $processPath -Raw | ConvertFrom-Json
                $run.processEvidence = [ordered]@{file="$scenarioName/process.json";sha256=(Get-FileHash -LiteralPath $processPath -Algorithm SHA256).Hash.ToLowerInvariant();
                    processId=$processEvidence.processId;temporaryPortableDirectory=$processEvidence.temporaryPortableDirectory;cleanupCompleted=$processEvidence.cleanupCompleted}
                if ($processEvidence.mode -ne $spec.mode -or $processEvidence.configuration -ne $spec.configuration -or
                    $processEvidence.executableSha256 -cne $report.executableSha256 -or !$processEvidence.cleanupCompleted -or
                    !$portableDirectories.Add($processEvidence.temporaryPortableDirectory)) { throw 'Diagnostic process identity, executable, cleanup or independent portable directory check failed' }

                $run.passed = $true
            } catch {
                $run.failure = $_.Exception.ToString()
                $failures.Add("$($scenarioName): $($_.Exception.Message)")
                Write-Warning "Resize diagnostic $scenarioName failed; continuing independent configurations: $($_.Exception.Message)"
            } finally {
                # Startup or case failure must still link any retained process/cleanup evidence.
                $processPath = Join-Path $folder 'process.json'
                if ($null -eq $run.processEvidence -and (Test-Path -LiteralPath $processPath)) {
                    try {
                        $processEvidence = Get-Content -LiteralPath $processPath -Raw | ConvertFrom-Json
                        $run.processEvidence = [ordered]@{file="$scenarioName/process.json";sha256=(Get-FileHash -LiteralPath $processPath -Algorithm SHA256).Hash.ToLowerInvariant();
                            processId=$processEvidence.processId;temporaryPortableDirectory=$processEvidence.temporaryPortableDirectory;cleanupCompleted=$processEvidence.cleanupCompleted}
                    } catch { $failures.Add("$($scenarioName) process-evidence: $($_.Exception.Message)") }
                }
                $run.stage = 'completed'
                $run.cases = @($script:fastResizeCases.ToArray())
                $runs.Add($run)
                $report.completedScenarios = $runs.Count
                $report.completedCases += $script:fastResizeCases.Count
                $report.scenarios = $runs.ToArray()
                $report.failures = $failures.ToArray()
                Save-ResizeDiagnosticCheckpoint $OutputRoot $report
            }
            # The scenario's existing finally exits its own app before the next portable copy starts.
            $processCheck = Wait-ResizeDiagnosticProcessExit
            $processCheck.scenario = $scenarioName
            $processChecks.Add($processCheck)
            $report.postScenarioProcessChecks = $processChecks.ToArray()
            Save-ResizeDiagnosticCheckpoint $OutputRoot $report
            if (!$processCheck.passed) {
                throw "A diagnostic Ditto process remained active or unreadable after $($processCheck.timeoutMs)ms: $($processCheck.samples[-1] | ConvertTo-Json -Depth 6 -Compress)"
            }
        }
    } catch {
        $failures.Add("matrix: $($_.Exception.Message)")
    } finally {
        try {
            if ($null -ne $originalFullWindowDragging) {
                [QuickPasteProbe]::SetFullWindowDragging($originalFullWindowDragging)
                $report.liveDragging.restored = [QuickPasteProbe]::GetFullWindowDragging()
                if ($report.liveDragging.restored -ne $originalFullWindowDragging) { throw 'Cannot restore isolated diagnostic live-drag setting' }
            }
        } catch { $failures.Add("cleanup-dragging: $($_.Exception.Message)") }
        try {
            if ($dpiChanged) {
                $restored = [QuickPasteProbe]::SetThreadDpiAwarenessContext($previousDpiContext)
                if ($restored -eq [IntPtr]::Zero) { throw 'Cannot restore diagnostic thread DPI context' }
            }
            $report.dpiContextRestored = $true
        } catch { $failures.Add("cleanup-dpi: $($_.Exception.Message)") }
        $env:DITTO_QUICK_PASTE_PROBE = $previousProbe
        $env:DITTO_QUICK_PASTE_RESIZE_DIAGNOSTIC = $previousMode
        $report.environmentRestored = $env:DITTO_QUICK_PASTE_PROBE -ceq $previousProbe -and $env:DITTO_QUICK_PASTE_RESIZE_DIAGNOSTIC -ceq $previousMode
        if (!$report.environmentRestored) { $failures.Add('Diagnostic environment restoration mismatch') }
        $report.activeScenario = $null
        $report.stage = 'completed'
        $report.failures = $failures.ToArray()
        $report.scenarios = $runs.ToArray()
        $report.passed = $failures.Count -eq 0 -and $report.completedScenarios -eq 2 -and $report.completedCases -eq 4
        Save-ResizeDiagnosticCheckpoint $OutputRoot $report
    }
    if (!$report.passed) { throw "Isolated resize diagnostics failed: $($failures -join '; ')" }
}

if ($DefinitionsOnly) { return }
[void](Assert-ResizeDiagnosticHost)
. (Join-Path $PSScriptRoot 'test-quick-paste.ps1') -DefinitionsOnly
Invoke-ResizeDiagnosticMatrix (Join-Path $PWD 'resize-diagnostics')
