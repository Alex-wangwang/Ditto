# Loaded only by the separate hosted-runner corner suite; no code runs on import.
function Save-CornerReference([IntPtr]$Window, [string]$Folder, [string]$Name, $Bounds) {
    if ([QuickPasteProbe]::IsWindowVisible($Window)) { throw 'Corner reference target must be hidden' }
    $frame = [QuickPasteProbe]::CaptureFastReference($Window, $Bounds)
    if ([QuickPasteProbe]::IsWindowVisible($Window)) { throw 'Corner target became visible during reference' }
    [int]$width = $Bounds.Right-$Bounds.Left
    [int]$height = $Bounds.Bottom-$Bounds.Top
    [int]$stride = ($width*3+3) -band (-bnot 3)
    $file = "$Name.bgr"
    $path = Join-Path $Folder $file
    [IO.File]::WriteAllBytes($path, $frame.Pixels)
    Save-FastResizePng ([pscustomobject]@{Width=$width;Height=$height}) $frame (Join-Path $Folder "$Name.png")
    return [ordered]@{file=$file;sha256=(Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant();
        bounds=$Bounds;width=$width;height=$height;stride=$stride;format='BGR24 top-down padded rows';targetHidden=$true}
}

function Get-CornerBackdropFailureEvidence([Exception]$Failure) {
    $current = $Failure
    while ($null -ne $current) {
        if ($current.Data.Contains('ResizeCornerBackdropEvidence')) { return $current.Data['ResizeCornerBackdropEvidence'] }
        $current = $current.InnerException
    }
    return $null
}

function Get-CornerBackdropFailureSession([Exception]$Failure) {
    $current = $Failure
    while ($null -ne $current) {
        if ($current.Data.Contains('ResizeCornerBackdropSession')) { return $current.Data['ResizeCornerBackdropSession'] }
        $current = $current.InnerException
    }
    return $null
}

function New-CornerBackdropCase([IntPtr]$Window, [string]$Folder, [string]$Name, [int]$HitTest) {
    $session = $null
    $failure = $null
    $reference = $null
    $errors = [Collections.Generic.List[Exception]]::new()
    $evidence = $null
    $rect = [QuickPasteProbe+Rect]::new()
    if (![QuickPasteProbe]::GetWindowRect($Window, [ref]$rect)) { throw 'Cannot read corner target geometry' }
    $capture = [QuickPasteProbe]::FastCaptureBounds($rect, [QuickPasteProbe]::GetDragWorkArea(), $HitTest)
    [int]$width = $capture.Right-$capture.Left
    [int]$height = $capture.Bottom-$capture.Top
    try {
        $session = [DittoResizeCornerBackdrop]::Start($capture.Left,$capture.Top,$width,$height,$Window)
        [QuickPasteProbe]::SetCornerTargetVisible($Window,$false)
        Start-Sleep -Milliseconds 160
        $reference = Save-CornerReference $Window $Folder "$Name.pre" $capture
    } catch {
        $failure = $_.Exception
        $errors.Add($failure)
        $evidence = Get-CornerBackdropFailureEvidence $failure
        if ($null -eq $session) { $session = Get-CornerBackdropFailureSession $failure }
    } finally {
        try {
            [QuickPasteProbe]::SetCornerTargetVisible($Window,$true)
            [uint32]$owner = 0
            [void][QuickPasteProbe]::GetWindowThreadProcessId($Window,[ref]$owner)
            [QuickPasteProbe]::ActivateChecked($Window,$owner)
            Start-Sleep -Milliseconds 160
        } catch { $errors.Add($_.Exception) }
    }
    if ($errors.Count) {
        if ($null -ne $session) {
            try { $session.Dispose() } catch { $errors.Add($_.Exception) }
            try { $evidence = $session.SnapshotEvidence() } catch { $errors.Add($_.Exception) }
        }
        try { $evidence | ConvertTo-Json -Depth 16 | Set-Content -LiteralPath (Join-Path $Folder "$Name.backdrop-startup-failure.json") -Encoding utf8 }
        catch { $errors.Add($_.Exception) }
        throw [AggregateException]::new('Corner backdrop startup or reference failed', $errors.ToArray())
    }
    return [ordered]@{session=$session;bounds=$capture;metadata=[ordered]@{case="$Name.json";pre=$reference;post=$null}}
}

function Complete-CornerBackdropCase([IntPtr]$Window, [string]$Folder, [string]$Name, $Case) {
    $errors = [Collections.Generic.List[Exception]]::new()
    try {
        [QuickPasteProbe]::SetCornerTargetVisible($Window,$false)
        Start-Sleep -Milliseconds 160
        $Case.metadata.post = Save-CornerReference $Window $Folder "$Name.post" $Case.bounds
        $path = Join-Path $Folder 'backdrop.json'
        $cases = [Collections.Generic.List[object]]::new()
        if (Test-Path -LiteralPath $path) {
            $previous = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
            $previousRgb = @($previous.expectedRgb) -join ','
            if ($previous.schemaVersion -ne 1 -or $previousRgb -cne '96,160,208' -or $previous.channelTolerance -ne 0) { throw 'Unexpected corner reference metadata contract' }
            foreach ($entry in @($previous.cases)) {
                if ($entry.case -ceq $Case.metadata.case) { throw 'Duplicate corner reference metadata' }
                $cases.Add($entry)
            }
        }
        $cases.Add($Case.metadata)
        [ordered]@{schemaVersion=1;expectedRgb=@(96,160,208);channelTolerance=0;cases=$cases.ToArray()} |
            ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $path -Encoding utf8
    } catch { $errors.Add($_.Exception) }
    finally {
        try { [QuickPasteProbe]::SetCornerTargetVisible($Window,$true) } catch { $errors.Add($_.Exception) }
    }
    if ($errors.Count) { throw [AggregateException]::new('Corner backdrop final reference failed', $errors.ToArray()) }
}
