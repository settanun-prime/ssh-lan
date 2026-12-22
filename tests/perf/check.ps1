# Reads the measurements, prints them beside the limit each one has to meet, and fails when one is missed.
# The limits come from published guidance and were fixed before any tuning; where each comes from is in docs/PERFORMANCE.md
param([Parameter(Mandatory)][string]$Dir, [Parameter(Mandatory)][ValidateSet('launch', 'scan', 'ui')][string]$Kind)
$ErrorActionPreference = 'Stop'
$new = @{}; $old = @{}
foreach ($f in Get-ChildItem -LiteralPath $Dir -Filter *.json) {
    $into = if ($f.Name -like 'old-*') { $old } else { $new }
    $o = Get-Content -LiteralPath $f.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
    foreach ($p in $o.PSObject.Properties) { $into[$p.Name] = $p.Value }
}
$limits = [ordered]@{
    launch_window_ms = 3000; controls_ready_ms = 3000
    click_first_frame_ms = 100
    startup_block_ms = 200; first_scan_block_ms = 200; test_button_block_ms = 200; find_ssh_hosts_block_ms = 200
    map_draw_block_ms = 200; map_view_group_block_ms = 200; map_view_link_block_ms = 200; map_select_block_ms = 200; map_resize_block_ms = 200
    open_scan_window_block_ms = 200; scan_window_idle_block_ms = 200; scan_window_rows_block_ms = 200
    open_ssh_dead_block_ms = 200; diagnose_dead_block_ms = 200; run_command_dead_block_ms = 200; invite_start_block_ms = 200; invite_stop_block_ms = 200
    startup_p95_ms = 50; first_scan_p95_ms = 50; test_button_p95_ms = 50; find_ssh_hosts_p95_ms = 50; map_draw_p95_ms = 50; map_select_p95_ms = 50
    map_resize_p95_ms = 50; open_ssh_dead_p95_ms = 50; diagnose_dead_p95_ms = 50; run_command_dead_p95_ms = 50
    open_scan_window_total_ms = 1000
    map_draw_total_ms = 500; map_view_group_total_ms = 500; map_view_link_total_ms = 500
    frame_p95_ms = 16.7
    scan_total_ms = 10000; own_net_scan_ms = 10000; scan_first_rows_ms = 1000; map_scan_done_ms = 10000
}
$bad = 0
'{0,-28} {1,9} {2,9} {3,9}' -f 'measured', 'before', 'after', 'limit'
foreach ($k in $limits.Keys) {
    $of = if ($k -eq 'launch_window_ms') { 'launch' } elseif ($k -in 'scan_total_ms', 'own_net_scan_ms', 'scan_first_rows_ms') { 'scan' } else { 'ui' }
    if ($of -ne $Kind) { continue }
    # a number that is not there was not measured, and that is not a pass
    if (-not $new.ContainsKey($k)) { $bad++; "NOT MEASURED: $k"; continue }
    $ok = [double]$new[$k] -le $limits[$k]
    if (-not $ok) { $bad++ }
    '{0,-28} {1,9} {2,9} {3,9}  {4}' -f $k, $old[$k], $new[$k], $limits[$k], $(if ($ok) { 'ok' } else { 'MISSED' })
}
foreach ($k in $new.Keys | Sort-Object) { if (-not $limits.Contains($k)) { '{0,-28} {1,9} {2,9}' -f $k, $old[$k], $new[$k] } }
foreach ($k in $new.Keys) { if ($k -like '*_error' -or $k -like '*_timeout') { $bad++; "STEP FAILED: $k $($new[$k])" } }
if ($Kind -eq 'ui' -and -not $new['range_box_works']) { $bad++; 'FAILED: the range box is ignored' }
if ($Kind -eq 'scan' -and [int]$new['scan_found'] -lt 30) { $bad++; "FAILED: the scan found $($new['scan_found']) of 30 machines with their banner and web page" }
"$bad missed"
exit $(if ($bad) { 1 } else { 0 })
