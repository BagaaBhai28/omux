# Run from Windows/ with the Windows SDK, Node, Go and Python Pillow installed.
param([Parameter(Mandatory)][string]$IdentityName,
      [Parameter(Mandatory)][string]$Publisher,
      [Parameter(Mandatory)][string]$PublisherDisplayName)
$ErrorActionPreference = 'Stop'
$layout = Join-Path $env:TEMP ("omux-store-" + [guid]::NewGuid())
$previous = $env:OMUX_MANAGED_LAYOUT
$oldKey = $env:OMUX_UPDATE_PUBLIC_KEY
try {
  $env:OMUX_MANAGED_LAYOUT = $layout
  Remove-Item Env:OMUX_UPDATE_PUBLIC_KEY -ErrorAction SilentlyContinue
  npm run package:windows
  if ($LASTEXITCODE) { throw 'Could not build Store layout' }
  python scripts/store-manifest.py $layout --name $IdentityName --publisher $Publisher --display $PublisherDisplayName
  if ($LASTEXITCODE) { throw 'Invalid Store identity or payload' }
  $tools = Join-Path ${env:ProgramFiles(x86)} 'Windows Kits\10\bin'
  $sdk = Get-ChildItem "$tools\*\x64\makeappx.exe" | Sort-Object FullName -Descending | Select-Object -First 1
  if (!$sdk) { throw 'Install the Windows SDK' }
  & $sdk.FullName pack /d $layout /p preview/Omux-x64.msix /o
  if ($LASTEXITCODE) { throw 'MakeAppx validation failed' }
} finally {
  $env:OMUX_MANAGED_LAYOUT = $previous
  $env:OMUX_UPDATE_PUBLIC_KEY = $oldKey
  if (Test-Path $layout) { Remove-Item -LiteralPath $layout -Recurse -Force }
}
