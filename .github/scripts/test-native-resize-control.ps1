# Independent single-HWND sampling control. Run only on a disposable hosted runner.
param([switch]$DefinitionsOnly)

$ErrorActionPreference = 'Stop'

function Save-NativeResizeControlCheckpoint([string]$OutputRoot, $Report) {
    $Report.updatedAtUtc = [DateTime]::UtcNow.ToString('o')
    $Report | ConvertTo-Json -Depth 24 | Set-Content -LiteralPath (Join-Path $OutputRoot 'summary.json') -Encoding utf8
}

function Get-NativeResizeControlErrors($Evidence, [switch]$AfterDispose) {
    $errors = [Collections.Generic.List[string]]::new()
    if ($null -eq $Evidence) { $errors.Add('Missing native control evidence'); return $errors.ToArray() }
    if ($Evidence.ProcessId -ne $PID -or $Evidence.ClockFrequency -ne [Diagnostics.Stopwatch]::Frequency -or
        !$Evidence.UiReady -or $Evidence.ChildWindowCount -ne 0 -or !$Evidence.ClientMatchesOuter -or
        !$Evidence.ActualClassName -or $Evidence.ActualClassName -cne $Evidence.ClassName) { $errors.Add('Native control identity, clock, class or single-surface geometry mismatch') }
    foreach ($field in 'Errors','CleanupErrors') { foreach ($failure in @($Evidence.$field)) { $errors.Add("$($field): $failure") } }
    if ($Evidence.RejectedPaintEvents -ne 0 -or $Evidence.RejectedSizeEvents -ne 0 -or $Evidence.RejectedErrors -ne 0) { $errors.Add('Native control evidence capacity was exceeded') }
    if ($Evidence.PaintEventCount -lt 1 -or $Evidence.PaintEvents.Count -ne $Evidence.PaintEventCount) { $errors.Add('Native control paint event evidence is incomplete') }
    if ($AfterDispose -and (!$Evidence.ThreadExited -or !$Evidence.Disposed -or !$Evidence.WindowDestroyed -or !$Evidence.ClassUnregistered)) { $errors.Add('Native control cleanup did not complete') }
    return $errors.ToArray()
}

function Get-NativeResizeControlStartupEvidence([Exception]$Failure) {
    $current = $Failure
    while ($null -ne $current) {
        if ($current.Data.Contains('NativeResizeControlEvidence')) { return $current.Data['NativeResizeControlEvidence'] }
        $current = $current.InnerException
    }
    return $null
}

function Invoke-NativeResizeControl([string]$OutputRoot) {
    $initialProcessCheck = Assert-ResizeDiagnosticHost
    $OutputRoot = [IO.Path]::GetFullPath($OutputRoot)
    New-Item -ItemType Directory -Path $OutputRoot -Force | Out-Null
    $failures = [Collections.Generic.List[string]]::new()
    $cases = [Collections.Generic.List[object]]::new()
    $originalDragging = $null
    $previousDpi = [IntPtr]::Zero
    $dpiChanged = $false
    $report = [ordered]@{schemaVersion=1;kind='independent-native-single-window-resize-control';commit=$env:GITHUB_SHA;run=$env:GITHUB_RUN_ID;
        stage='starting';activeEdge=$null;expectedCases=2;completedCases=0;passed=$false;failures=@();cases=@();
        initialProcessCheck=$initialProcessCheck;processId=$PID;updatedAtUtc=$null;
        sourceSha256=(Get-FileHash -LiteralPath (Join-Path $PSScriptRoot 'native-resize-control.cs') -Algorithm SHA256).Hash.ToLowerInvariant();
        samplerSha256=(Get-FileHash -LiteralPath (Join-Path $PSScriptRoot 'test-quick-paste.ps1') -Algorithm SHA256).Hash.ToLowerInvariant();
        liveDragging=[ordered]@{original=$null;enabled=$null;restored=$null;persistedToProfile=$false;broadcast=$false};dpiContextRestored=$false;
        meaning='A separate native single-HWND control in the PowerShell process reuses the product sampler and real mouse profiles. The full client is painted from one CPU pattern with two size/generation markers. GDI return values and EndPaint completion do not establish desktop presentation. Recorded marker or content delays are observations, not automatic product fixes or proof of capture/compositor causation.'}
    Save-NativeResizeControlCheckpoint $OutputRoot $report
    try {
        $previousDpi = [QuickPasteProbe]::SetThreadDpiAwarenessContext([IntPtr](-4))
        if ($previousDpi -eq [IntPtr]::Zero) { throw 'Cannot set native control DPI context' }
        $dpiChanged = $true
        $originalDragging = [QuickPasteProbe]::GetFullWindowDragging()
        $report.liveDragging.original = $originalDragging
        [QuickPasteProbe]::SetFullWindowDragging($true)
        $report.liveDragging.enabled = [QuickPasteProbe]::GetFullWindowDragging()
        if (!$report.liveDragging.enabled) { throw 'Cannot enable isolated native control live dragging' }
        foreach ($edge in 'bottom','left') {
            $folder = Join-Path $OutputRoot $edge
            New-Item -ItemType Directory -Path $folder -Force | Out-Null
            $control = $null
            $safeToContinue = $true
            $entry = [ordered]@{edge=$edge;stage='starting';passed=$false;failures=@();caseSummary="$edge/summary.json";evidenceFile="$edge/native-evidence.json";evidenceSha256=$null}
            $caseErrors = [Collections.Generic.List[string]]::new()
            $evidence = [ordered]@{schemaVersion=1;edge=$edge;startupFailure=$null;before=$null;after=$null;afterDispose=$null}
            $report.activeEdge = $edge
            $report.stage = 'running'
            Save-NativeResizeControlCheckpoint $OutputRoot $report
            try {
                $bounds = [QuickPasteProbe]::FitDragBounds([QuickPasteProbe]::GetDragWorkArea())
                [int]$width = $bounds.Right-$bounds.Left
                [int]$height = $bounds.Bottom-$bounds.Top
                $safeToContinue = $false
                $control = [NativeResizeControl]::Start($bounds.Left,$bounds.Top,$width,$height)
                [QuickPasteProbe]::RequireWindow($control.Handle,[uint32]$PID,'native control startup')
                $evidence.before = $control.SnapshotEvidence()
                $initialErrors = @(Get-NativeResizeControlErrors $evidence.before)
                if ($initialErrors.Count) { throw ($initialErrors -join '; ') }
                $script:fastResizeCases = [Collections.Generic.List[object]]::new()
                Test-FastDesktopResize $control.Handle 'native-control' 0 -OutputDirectory $folder -Edges @($edge) -StepPixels @(24) -CaptureTimingOnly
                if ($script:fastResizeCases.Count -ne 1 -or !$script:fastResizeCases[0].passed) { throw 'Native control did not complete its exact passing case' }
            } catch {
                $caseErrors.Add("body: $($_.Exception.ToString())")
                if ($null -eq $control) {
                    try {
                        $evidence.startupFailure = Get-NativeResizeControlStartupEvidence $_.Exception
                        if ($null -ne $evidence.startupFailure) {
                            $startup = $evidence.startupFailure
                            $safeToContinue = $startup.ThreadExited -and $startup.Disposed -and
                                ($startup.CreatedWindow -eq 0 -or ($startup.WindowDestroyed -and $startup.ClassUnregistered))
                        }
                    }
                    catch { $caseErrors.Add("startup-evidence: $($_.Exception.ToString())") }
                }
            } finally {
                if ($null -ne $control) {
                    try {
                        $evidence.after = $control.SnapshotEvidence()
                        foreach ($failure in @(Get-NativeResizeControlErrors $evidence.after)) { $caseErrors.Add("snapshot: $failure") }
                    } catch { $caseErrors.Add("snapshot: $($_.Exception.ToString())") }
                    try { $control.Dispose() } catch { $caseErrors.Add("dispose: $($_.Exception.ToString())") }
                    try {
                        $evidence.afterDispose = $control.SnapshotEvidence()
                        foreach ($failure in @(Get-NativeResizeControlErrors $evidence.afterDispose -AfterDispose)) { $caseErrors.Add("final-snapshot: $failure") }
                        $safeToContinue = $evidence.afterDispose.ThreadExited -and $evidence.afterDispose.Disposed -and
                            $evidence.afterDispose.WindowDestroyed -and $evidence.afterDispose.ClassUnregistered
                    } catch { $caseErrors.Add("final-snapshot: $($_.Exception.ToString())") }
                }
                if (!$safeToContinue) { $caseErrors.Add('cleanup-state: Native control exit is incomplete or unknown; subsequent control cases are blocked') }
                try {
                    $evidencePath = Join-Path $folder 'native-evidence.json'
                    $evidence | ConvertTo-Json -Depth 24 | Set-Content -LiteralPath $evidencePath -Encoding utf8
                    $entry.evidenceSha256 = (Get-FileHash -LiteralPath $evidencePath -Algorithm SHA256).Hash.ToLowerInvariant()
                } catch { $caseErrors.Add("save-evidence: $($_.Exception.ToString())") }
                $entry.stage = 'completed'
                $entry.failures = $caseErrors.ToArray()
                $entry.passed = $caseErrors.Count -eq 0
                $cases.Add($entry)
                foreach ($failure in $caseErrors) { $failures.Add("$($edge): $failure") }
                $report.cases = $cases.ToArray()
                $report.completedCases = $cases.Count
                $report.failures = $failures.ToArray()
                Save-NativeResizeControlCheckpoint $OutputRoot $report
            }
            if (!$safeToContinue) { break }
        }
    } catch {
        $failures.Add("control: $($_.Exception.ToString())")
    } finally {
        try {
            if ($null -ne $originalDragging) {
                [QuickPasteProbe]::SetFullWindowDragging($originalDragging)
                $report.liveDragging.restored = [QuickPasteProbe]::GetFullWindowDragging()
                if ($report.liveDragging.restored -ne $originalDragging) { throw 'Cannot restore isolated native control live dragging' }
            }
        } catch { $failures.Add("restore-dragging: $($_.Exception.ToString())") }
        try {
            if ($dpiChanged -and [QuickPasteProbe]::SetThreadDpiAwarenessContext($previousDpi) -eq [IntPtr]::Zero) { throw 'Cannot restore native control DPI context' }
            $report.dpiContextRestored = $true
        } catch { $failures.Add("restore-dpi: $($_.Exception.ToString())") }
        $report.activeEdge = $null
        $report.stage = 'completed'
        $report.failures = $failures.ToArray()
        $report.cases = $cases.ToArray()
        $report.passed = $failures.Count -eq 0 -and $cases.Count -eq 2
        try { Save-NativeResizeControlCheckpoint $OutputRoot $report }
        catch {
            $failures.Add("save-final-checkpoint: $($_.Exception.ToString())")
            $report.failures = $failures.ToArray()
            $report.passed = $false
        }
    }
    if (!$report.passed) { throw "Native resize control failed: $($failures -join '; ')" }
}

if ($DefinitionsOnly) { return }
. (Join-Path $PSScriptRoot 'diagnose-quick-paste-resize.ps1') -DefinitionsOnly
[void](Assert-ResizeDiagnosticHost)
. (Join-Path $PSScriptRoot 'test-quick-paste.ps1') -DefinitionsOnly
Add-Type -Path (Join-Path $PSScriptRoot 'native-resize-control.cs')
Invoke-NativeResizeControl (Join-Path $PWD 'native-control')
