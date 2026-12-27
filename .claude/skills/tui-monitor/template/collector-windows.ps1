# tuimon Windows collector: read-only, prints one JSON stats line per interval.
# Sent over ssh via `powershell -NoProfile -NonInteractive -EncodedCommand` (no
# file copied, no WMI/CIM, no writes). Works on PowerShell 5.1 and PowerShell 7.
$ErrorActionPreference='Stop'
if($null -eq $MonitorInterval){$MonitorInterval=if($env:TUIMON_INTERVAL){[double]$env:TUIMON_INTERVAL}else{2}}
$iv=[Math]::Max(1,[double]$MonitorInterval)
$ci=$null;$ce=$null
try{Add-Type -AssemblyName Microsoft.VisualBasic;$ci=New-Object Microsoft.VisualBasic.Devices.ComputerInfo}catch{$ce='memory unreadable'}
$cp=@('\Processor(*)\% Processor Time','\System\Processor Queue Length','\System\System Up Time','\Memory\Available Bytes')
$pc=@{};$pa=$null
function Stat{
$e=$null;$c=$null;$q=$null;$u=0;$a=$null
try{foreach($x in (Get-Counter -Counter $cp -MaxSamples 1).CounterSamples){
$p=$x.Path.ToLower()
if($p -like '*\% processor time' -and $x.InstanceName -eq '_total'){$c=[Math]::Round([double]$x.CookedValue,1)}
elseif($p -like '*\processor queue length'){$q=[int]$x.CookedValue}
elseif($p -like '*\system up time'){$u=[int64]$x.CookedValue}
elseif($p -like '*\available bytes'){$a=[int64]$x.CookedValue}
}}catch{$e='perf counters unreadable (add user to Performance Monitor Users)'}
$dt=0;$df=0
foreach($d in [IO.DriveInfo]::GetDrives()){if($d.DriveType -eq 'Fixed' -and $d.IsReady){if($dt -eq 0 -or $d.Name -like 'C:*'){$dt=[int64]$d.TotalSize;$df=[int64]$d.TotalFreeSpace}}}
$mt=0;$os='Windows'
if($ci){$mt=[int64]$ci.TotalPhysicalMemory;if($null -eq $a){$a=[int64]$ci.AvailablePhysicalMemory};$nm=[string]$ci.OSFullName;if(-not $nm){$nm='Windows'};$os=($nm+' '+[string]$ci.OSVersion).Trim()}
if($null -eq $a){$a=0}
$nw=[DateTime]::UtcNow;$el=if($script:pa){[Math]::Max(0.2,($nw-$script:pa).TotalSeconds)}else{0}
$cc=@{};$g=@{}
foreach($pr in @(Get-Process)){
$n=[string]$pr.ProcessName;if(-not $n -or $n -eq 'Idle' -or $n -eq '_Total'){continue}
if($n.Length -gt 32){$n=$n.Substring(0,32)}
$s=0.0;try{$s=[double]$pr.TotalProcessorTime.TotalSeconds}catch{}
$cc[$pr.Id]=$s;$pt=0.0
if($el -gt 0 -and $script:pc.ContainsKey($pr.Id)){$dl=$s-[double]$script:pc[$pr.Id];if($dl -gt 0){$pt=100.0*$dl/$el}}
$r=0;try{$r=[int64]$pr.WorkingSet64}catch{}
if(-not $g.ContainsKey($n)){$g[$n]=@(0.0,[int64]0,0)}
$v=$g[$n];$v[0]+=$pt;$v[1]+=$r;$v[2]+=1
}
$script:pc=$cc;$script:pa=$nw
$top=@($g.GetEnumerator()|Sort-Object {$_.Value[0]},{$_.Value[1]} -Descending|Select-Object -First 8|ForEach-Object{[ordered]@{n=$_.Key;cpu=[Math]::Round($_.Value[0],1);rss=[int64]$_.Value[1];c=[int]$_.Value[2]}})
if(-not $e -and $ce){$e=$ce}
[ordered]@{host=[string]$env:COMPUTERNAME;os=$os;ncpu=[Environment]::ProcessorCount;t=[Math]::Round(($nw-[DateTime]'1970-01-01').TotalSeconds,3);up=$u;load=@(0,0,0);queue=$q;cpu=$c;mem=[ordered]@{total=$mt;used=[Math]::Max(0,$mt-$a)};disk=[ordered]@{total=$dt;free=$df};top=$top;err=$e}
}
while($true){
try{$l=Stat|ConvertTo-Json -Compress -Depth 4}catch{$l=(@{host=[string]$env:COMPUTERNAME;err=[string]$_.Exception.Message}|ConvertTo-Json -Compress)}
try{[Console]::Out.WriteLine($l);[Console]::Out.Flush()}catch{break}
Start-Sleep -Milliseconds ([int]($iv*1000))
}
