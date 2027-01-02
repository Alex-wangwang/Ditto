# Full rounded-edge and released-area checks on a disposable hosted runner.
param([switch]$DefinitionsOnly)

$ErrorActionPreference = 'Stop'

function Get-ResizeCornerPlan {
    foreach ($configuration in 'default','caption-top-native-scrollbar') {
        $radius = if ($configuration -eq 'default') { 12 } else { 24 }
        $options = @('QuickPasteCornerRadius=' + $radius)
        if ($configuration -eq 'caption-top-native-scrollbar') {
            $options += @('CaptionPos=4','UseModernScrollBar=0','ShowScrollBar=1')
        }
        foreach ($profile in 'fast','slow') {
            [ordered]@{mode=0;configuration=$configuration;radius=$radius;profile=$profile;slowProfile=($profile -eq 'slow');options=@($options)}
        }
    }
}

function Save-ResizeCornerCheckpoint([string]$OutputRoot, $Report) {
    $Report.updatedAtUtc = [DateTime]::UtcNow.ToString('o')
    $Report | ConvertTo-Json -Depth 24 | Set-Content -LiteralPath (Join-Path $OutputRoot 'summary.json') -Encoding utf8
}

function Invoke-ResizeCornerAnalysis([string]$Folder, [string]$AnalyzerPath, [string[]]$CaseNames) {
    $analysisPath = Join-Path $Folder 'corner-analysis.json'
    $result = [ordered]@{file='corner-analysis.json';sha256=$null;exitCode=$null;invocationError=$null;
        output=@();schemaVersion=$null;status=$null;passed=$false;caseCount=0;errors=@();accepted=$false}
    try {
        $result.output = @(& python -B $AnalyzerPath --input $Folder --backdrop (Join-Path $Folder 'backdrop.json') --output $analysisPath 2>&1 | ForEach-Object { $_.ToString() })
        $result.exitCode = $LASTEXITCODE
    } catch {
        $result.exitCode = $LASTEXITCODE
        $result.invocationError = $_.Exception.ToString()
    }
    try {
        $analysis = Get-Content -LiteralPath $analysisPath -Raw | ConvertFrom-Json
        $result.sha256 = (Get-FileHash -LiteralPath $analysisPath -Algorithm SHA256).Hash.ToLowerInvariant()
        $result.schemaVersion = $analysis.schemaVersion
        $result.status = $analysis.status
        $result.passed = $analysis.passed -is [bool] -and $analysis.passed
        $result.caseCount = @($analysis.cases).Count
        $result.errors = @($analysis.errors)
        $actualNames = @($analysis.cases | ForEach-Object { [string]$_.name } | Sort-Object)
        $expectedNames = @($CaseNames | Sort-Object)
        $namesMatch = ($actualNames.Count -eq $expectedNames.Count) -and
            (($actualNames -join [char]0) -ceq ($expectedNames -join [char]0))
        $result.accepted = $null -eq $result.invocationError -and $result.exitCode -eq 0 -and
            $analysis.schemaVersion -eq 1 -and $analysis.status -ceq 'pass' -and $result.passed -and
            @($analysis.errors).Count -eq 0 -and $result.caseCount -eq 4 -and $namesMatch -and
            @($analysis.cases | Where-Object { $_.passed -isnot [bool] -or !$_.passed -or $_.status -cne 'pass' }).Count -eq 0
    } catch {
        $result.errors = @($result.errors) + @($_.Exception.ToString())
    }
    return $result
}

function Invoke-ResizeCornerMatrix([string]$OutputRoot) {
    $script:resizeCornerCleanupBlocked = $false
    $initialProcessCheck = Assert-ResizeDiagnosticHost
    $OutputRoot = [IO.Path]::GetFullPath($OutputRoot)
    New-Item -ItemType Directory -Path $OutputRoot -Force | Out-Null
    $analyzerPath = Join-Path $PSScriptRoot 'analyze-resize-corners.py'
    $previousProbe = $env:DITTO_QUICK_PASTE_PROBE
    $previousMode = $env:DITTO_QUICK_PASTE_RESIZE_DIAGNOSTIC
    $originalDragging = $null
    $previousDpi = [IntPtr]::Zero
    $dpiChanged = $false
    $runs = [Collections.Generic.List[object]]::new()
    $processChecks = [Collections.Generic.List[object]]::new()
    $failures = [Collections.Generic.List[string]]::new()
    $portableDirectories = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $report = [ordered]@{schemaVersion=1;kind='isolated-rounded-edge-resize-matrix';commit=$env:GITHUB_SHA;run=$env:GITHUB_RUN_ID;
        executableSha256=(Get-FileHash -LiteralPath 'dist/Ditto/Ditto.exe' -Algorithm SHA256).Hash.ToLowerInvariant();
        samplerSha256=(Get-FileHash -LiteralPath (Join-Path $PSScriptRoot 'test-quick-paste.ps1') -Algorithm SHA256).Hash.ToLowerInvariant();
        analyzerSha256=(Get-FileHash -LiteralPath $analyzerPath -Algorithm SHA256).Hash.ToLowerInvariant();
        expectedScenarios=4;expectedCases=16;completedScenarios=0;completedCases=0;stage='starting';activeScenario=$null;passed=$false;
        initialProcessCheck=$initialProcessCheck;postScenarioProcessChecks=@();scenarios=@();failures=@();updatedAtUtc=$null;
        liveDragging=[ordered]@{original=$null;enabled=$null;restored=$null;persistedToProfile=$false;broadcast=$false};
        environmentRestored=$false;dpiContextRestored=$false;backdropCleanupBlocked=$false;
        coverage='Four independent temporary portable processes and synthetic databases cover radius 12 and 24, fast and slow real mouse input, and all four sizing edges. A separate nonblack backdrop is captured with the target hidden before and after each case; the analyzer verifies those pixels and checks the full current rounded edge and old-window released area. Standard checks and thresholds remain separate. Samples do not prove that no artifact occurred between captures or establish DWM presentation timing.'}
    try {
        Save-ResizeCornerCheckpoint $OutputRoot $report
        $env:DITTO_QUICK_PASTE_PROBE = '1'
        $env:DITTO_QUICK_PASTE_RESIZE_DIAGNOSTIC = '0'
        $previousDpi = [QuickPasteProbe]::SetThreadDpiAwarenessContext([IntPtr](-4))
        if ($previousDpi -eq [IntPtr]::Zero) { throw 'Cannot set corner-check thread DPI context' }
        $dpiChanged = $true
        $originalDragging = [QuickPasteProbe]::GetFullWindowDragging()
        $report.liveDragging.original = $originalDragging
        [QuickPasteProbe]::SetFullWindowDragging($true)
        $report.liveDragging.enabled = [QuickPasteProbe]::GetFullWindowDragging()
        if (!$report.liveDragging.enabled) { throw 'Cannot enable isolated corner-check live dragging' }
        foreach ($spec in @(Get-ResizeCornerPlan)) {
            $scenarioName = "$($spec.configuration)/$($spec.profile)"
            $folder = Join-Path $OutputRoot $scenarioName
            New-Item -ItemType Directory -Path $folder -Force | Out-Null
            $script:fastResizeCases = [Collections.Generic.List[object]]::new()
            $caseErrors = [Collections.Generic.List[string]]::new()
            $run = [ordered]@{mode=0;configuration=$spec.configuration;radius=$spec.radius;profile=$spec.profile;
                stage='starting';passed=$false;failures=@();cases=@();caseMetadata=@();processEvidence=$null;analysis=$null;caseSummary="$scenarioName/summary.json"}
            $report.activeScenario = $scenarioName
            $report.stage = 'running'
            Save-ResizeCornerCheckpoint $OutputRoot $report
            try {
                [void](Test-QuickPaste $spec.configuration $spec.radius $spec.options -ResizeDiagnostic @{mode=0;outputDirectory=$folder;cornerChecks=$true;slowProfile=[bool]$spec.slowProfile})
            } catch { $caseErrors.Add("body: $($_.Exception.ToString())") }
            finally {
                $run.cases = @($script:fastResizeCases.ToArray())
                try {
                    if ($run.cases.Count -ne 4 -or @($run.cases | Where-Object { $_.passed -isnot [bool] -or !$_.passed }).Count) { throw 'Corner scenario did not complete four passing cases' }
                    if (@($run.cases | ForEach-Object { $_.name } | Sort-Object -Unique).Count -ne 4 -or
                        @($run.cases | ForEach-Object { $_.file } | Sort-Object -Unique).Count -ne 4) { throw 'Corner scenario case identities were duplicated' }
                    $caseMetadata = [Collections.Generic.List[object]]::new()
                    foreach ($case in $run.cases) {
                        if (!$case.name -or !$case.file -or [IO.Path]::GetFileName($case.file) -cne $case.file -or
                            [IO.Path]::GetFileNameWithoutExtension($case.file) -cne $case.name -or
                            !(Test-Path -LiteralPath (Join-Path $folder $case.file) -PathType Leaf)) { throw 'Corner scenario case file contract failed' }
                        $casePath = Join-Path $folder $case.file
                        $caseData = Get-Content -LiteralPath $casePath -Raw | ConvertFrom-Json
                        if (($caseData.actualDpi -isnot [int] -and $caseData.actualDpi -isnot [long]) -or $caseData.actualDpi -le 0) { throw 'Corner case DPI must be a positive integer' }
                        [int]$expectedRadius = [math]::Floor($spec.radius*$caseData.actualDpi/96+0.5)
                        [int]$expectedSteps = if ($spec.slowProfile) { 48 } else { 192 }
                        [int]$expectedDelay = if ($spec.slowProfile) { 100 } else { 12 }
                        [int]$expectedCycles = if ($spec.slowProfile) { 6 } else { 24 }
                        [int]$expectedMinimumSpeed = if ($spec.slowProfile) { 100 } else { 600 }
                        [int]$expectedHoldEvery = if ($spec.slowProfile) { 1 } else { 4 }
                        if ($caseData.schemaVersion -ne 2 -or $caseData.name -cne $case.name -or
                            $caseData.configuration -cne $spec.configuration -or $caseData.passed -isnot [bool] -or !$caseData.passed -or @($caseData.errors).Count -ne 0 -or
                            $caseData.hitTest -notin 10,11,12,15 -or $caseData.pixels.radiusPixels -ne $expectedRadius -or
                            $caseData.cornerBackdrop.schemaVersion -ne 1 -or $caseData.cornerBackdrop.metadata -cne 'backdrop.json' -or
                            $caseData.cornerBackdrop.profile -cne $spec.profile -or (@($caseData.cornerBackdrop.expectedRgb) -join ',') -cne '96,160,208' -or
                            $caseData.profile.stepPixels -ne 24 -or $caseData.profile.stepDelayMs -ne $expectedDelay -or
                            $caseData.profile.totalSteps -ne $expectedSteps -or $caseData.profile.cycles -ne $expectedCycles -or
                            $caseData.profile.amplitude -ne 96 -or $caseData.profile.minimumAverageSpeed -ne $expectedMinimumSpeed -or
                            $caseData.profile.holdEveryCycles -ne $expectedHoldEvery -or $caseData.profile.holdDurationMs -ne 120 -or
                            $caseData.profile.expectedPeakHolds -ne 6) { throw 'Corner case configuration, DPI radius or fixed profile contract failed' }
                        $caseMetadata.Add([ordered]@{file=$case.file;sha256=(Get-FileHash -LiteralPath $casePath -Algorithm SHA256).Hash.ToLowerInvariant();
                            hitTest=$caseData.hitTest;actualDpi=$caseData.actualDpi;radiusPixels=$caseData.pixels.radiusPixels;profile=$caseData.cornerBackdrop.profile})
                    }
                    $run.caseMetadata = $caseMetadata.ToArray()
                    if ((@($caseMetadata | ForEach-Object { $_.hitTest } | Sort-Object) -join ',') -cne '10,11,12,15') { throw 'Corner scenario must contain exactly one case for each of four sizing edges' }
                } catch { $caseErrors.Add("cases: $($_.Exception.ToString())") }
                try {
                    $processPath = Join-Path $folder 'process.json'
                    $process = Get-Content -LiteralPath $processPath -Raw | ConvertFrom-Json
                    $run.processEvidence = [ordered]@{file="$scenarioName/process.json";sha256=(Get-FileHash -LiteralPath $processPath -Algorithm SHA256).Hash.ToLowerInvariant();
                        processId=$process.processId;temporaryPortableDirectory=$process.temporaryPortableDirectory;cleanupCompleted=$process.cleanupCompleted}
                    if ($process.mode -ne 0 -or $process.configuration -cne $spec.configuration -or $process.processId -le 0 -or
                        $process.executableSha256 -cne $report.executableSha256 -or $process.cleanupCompleted -isnot [bool] -or
                        !$process.cleanupCompleted -or !$process.temporaryPortableDirectory -or !$portableDirectories.Add($process.temporaryPortableDirectory)) {
                        throw 'Corner process identity, executable, cleanup or independent portable directory check failed'
                    }
                } catch { $caseErrors.Add("process-evidence: $($_.Exception.ToString())") }
                try {
                    $run.analysis = Invoke-ResizeCornerAnalysis $folder $analyzerPath @($run.cases | ForEach-Object { $_.name })
                    if (!$run.analysis.accepted) { throw "Corner analysis did not pass: exit=$($run.analysis.exitCode), status=$($run.analysis.status), errors=$($run.analysis.errors -join '; '), invocation=$($run.analysis.invocationError)" }
                } catch { $caseErrors.Add("analysis: $($_.Exception.ToString())") }
                $run.stage = 'completed'
                $run.failures = $caseErrors.ToArray()
                $run.passed = $caseErrors.Count -eq 0
                $runs.Add($run)
                foreach ($failure in $caseErrors) { $failures.Add("$($scenarioName): $failure") }
                $report.completedScenarios = $runs.Count
                $report.completedCases += $run.cases.Count
                $report.scenarios = $runs.ToArray()
                $report.failures = $failures.ToArray()
                try { Save-ResizeCornerCheckpoint $OutputRoot $report }
                catch { $failures.Add("$($scenarioName) checkpoint: $($_.Exception.ToString())") }
            }
            # Existing Test-QuickPaste cleanup owns its process; unknown exit blocks new input.
            $safeToContinue = $false
            try {
                $processCheck = Wait-ResizeDiagnosticProcessExit
                $processCheck.scenario = $scenarioName
                $processChecks.Add($processCheck)
                $report.postScenarioProcessChecks = $processChecks.ToArray()
                $safeToContinue = $processCheck.passed
                if (!$safeToContinue) { $failures.Add("$($scenarioName) exit: active or unreadable Ditto process remains: $($processCheck | ConvertTo-Json -Depth 8 -Compress)") }
            } catch { $failures.Add("$($scenarioName) exit: $($_.Exception.ToString())") }
            $report.backdropCleanupBlocked = [bool]$script:resizeCornerCleanupBlocked
            if ($report.backdropCleanupBlocked) {
                $safeToContinue = $false
                $failures.Add("$($scenarioName) backdrop-cleanup: backdrop exit is incomplete or unknown; subsequent scenarios are blocked")
            }
            $report.failures = $failures.ToArray()
            try { Save-ResizeCornerCheckpoint $OutputRoot $report }
            catch { $failures.Add("$($scenarioName) exit-checkpoint: $($_.Exception.ToString())") }
            if (!$safeToContinue) { break }
        }
    } catch { $failures.Add("matrix: $($_.Exception.ToString())") }
    finally {
        try {
            if ($null -ne $originalDragging) {
                [QuickPasteProbe]::SetFullWindowDragging($originalDragging)
                $report.liveDragging.restored = [QuickPasteProbe]::GetFullWindowDragging()
                if ($report.liveDragging.restored -ne $originalDragging) { throw 'Cannot restore isolated corner-check live dragging' }
            }
        } catch { $failures.Add("cleanup-dragging: $($_.Exception.ToString())") }
        try {
            if ($dpiChanged -and [QuickPasteProbe]::SetThreadDpiAwarenessContext($previousDpi) -eq [IntPtr]::Zero) { throw 'Cannot restore corner-check thread DPI context' }
            $report.dpiContextRestored = $true
        } catch { $failures.Add("cleanup-dpi: $($_.Exception.ToString())") }
        $env:DITTO_QUICK_PASTE_PROBE = $previousProbe
        $env:DITTO_QUICK_PASTE_RESIZE_DIAGNOSTIC = $previousMode
        $report.environmentRestored = $env:DITTO_QUICK_PASTE_PROBE -ceq $previousProbe -and $env:DITTO_QUICK_PASTE_RESIZE_DIAGNOSTIC -ceq $previousMode
        if (!$report.environmentRestored) { $failures.Add('Corner-check environment restoration mismatch') }
        $report.activeScenario = $null
        $report.backdropCleanupBlocked = [bool]$script:resizeCornerCleanupBlocked
        $report.stage = 'completed'
        $report.failures = $failures.ToArray()
        $report.scenarios = $runs.ToArray()
        $report.passed = $failures.Count -eq 0 -and $report.completedScenarios -eq 4 -and $report.completedCases -eq 16
        try { Save-ResizeCornerCheckpoint $OutputRoot $report }
        catch {
            $failures.Add("save-final-checkpoint: $($_.Exception.ToString())")
            $report.failures = $failures.ToArray()
            $report.passed = $false
        }
    }
    if (!$report.passed) { throw "Isolated rounded-edge resize checks failed: $($failures -join '; ')" }
}

if ($DefinitionsOnly) { return }
. (Join-Path $PSScriptRoot 'diagnose-quick-paste-resize.ps1') -DefinitionsOnly
[void](Assert-ResizeDiagnosticHost)
. (Join-Path $PSScriptRoot 'test-quick-paste.ps1') -DefinitionsOnly
. (Join-Path $PSScriptRoot 'resize-corner-helpers.ps1')
Add-Type -Path (Join-Path $PSScriptRoot 'resize-corner-backdrop.cs')
Invoke-ResizeCornerMatrix (Join-Path $PWD 'resize-corners')
