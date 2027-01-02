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

function Get-CornerBackdropFailureData([Exception]$Failure, [string]$Key) {
    $pending = [Collections.Generic.Queue[Exception]]::new()
    $visited = [Collections.Generic.HashSet[Exception]]::new()
    if ($null -ne $Failure) { $pending.Enqueue($Failure) }
    [int]$count = 0
    while ($pending.Count -gt 0 -and $count -lt 256) {
        $current = $pending.Dequeue()
        if (!$visited.Add($current)) { continue }
        $count++
        # A wrapper's explicit null is authoritative; do not reuse stale inner evidence.
        if ($current.Data.Contains($Key)) { return [pscustomobject]@{Found=$true;Value=$current.Data[$Key]} }
        if ($current -is [AggregateException]) { foreach ($inner in $current.InnerExceptions) { $pending.Enqueue($inner) } }
        elseif ($null -ne $current.InnerException) { $pending.Enqueue($current.InnerException) }
    }
    return [pscustomobject]@{Found=$false;Value=$null}
}

function Get-CornerBackdropFailureEvidence([Exception]$Failure) {
    return (Get-CornerBackdropFailureData $Failure 'ResizeCornerBackdropEvidence').Value
}

function Get-CornerBackdropFailureSession([Exception]$Failure) {
    return (Get-CornerBackdropFailureData $Failure 'ResizeCornerBackdropSession').Value
}

function Get-CornerBackdropFailureStartAttempted([Exception]$Failure) {
    $data = Get-CornerBackdropFailureData $Failure 'ResizeCornerBackdropStartAttempted'
    # false is a scalar output, distinct from missing/null or malformed metadata.
    if ($data.Found -and $data.Value -is [bool]) { return [bool]$data.Value }
    return $null
}

function New-CornerBackdropCase([IntPtr]$Window, [string]$Folder, [string]$Name, [int]$HitTest) {
    $session = $null
    $failure = $null
    $reference = $null
    $errors = [Collections.Generic.List[Exception]]::new()
    $evidence = $null
    $startAttempted = $false
    try {
        $rect = [QuickPasteProbe+Rect]::new()
        if (![QuickPasteProbe]::GetWindowRect($Window, [ref]$rect)) { throw 'Cannot read corner target geometry' }
        $capture = [QuickPasteProbe]::FastCaptureBounds($rect, [QuickPasteProbe]::GetDragWorkArea(), $HitTest)
        [int]$width = $capture.Right-$capture.Left
        [int]$height = $capture.Bottom-$capture.Top
        $startAttempted = $true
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
        try { [QuickPasteProbe]::SetCornerTargetVisible($Window,$true) } catch { $errors.Add($_.Exception) }
        try {
            [uint32]$owner = 0
            [uint32]$thread = [QuickPasteProbe]::GetWindowThreadProcessId($Window,[ref]$owner)
            if ($thread -eq 0 -or $owner -eq 0) { throw 'Cannot read corner target identity for restoration' }
            [QuickPasteProbe]::ActivateChecked($Window,$owner)
            Start-Sleep -Milliseconds 160
        } catch { $errors.Add($_.Exception) }
    }
    if ($errors.Count) {
        if ($null -ne $session) {
            try { $session.Dispose() } catch { $errors.Add($_.Exception) }
            try { $evidence = $session.SnapshotEvidence() } catch { $evidence = $null; $errors.Add($_.Exception) }
        }
        try { $evidence | ConvertTo-Json -Depth 16 | Set-Content -LiteralPath (Join-Path $Folder "$Name.backdrop-startup-failure.json") -Encoding utf8 }
        catch { $errors.Add($_.Exception) }
        $aggregate = [AggregateException]::new('Corner backdrop startup or reference failed', $errors.ToArray())
        $aggregate.Data['ResizeCornerBackdropSession'] = $session
        $aggregate.Data['ResizeCornerBackdropEvidence'] = $evidence
        $aggregate.Data['ResizeCornerBackdropStartAttempted'] = [bool]$startAttempted
        throw $aggregate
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
