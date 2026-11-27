<#
.SYNOPSIS
    Builds a shareable Kodi Add-on Repository ready for GitHub Pages.

.DESCRIPTION
    Reads add-on .zip files from .\incoming\, builds the repository add-on
    (repository.felmel), generates zips\addons.xml, zips\addons.xml.md5,
    index.html, and .nojekyll with forward-slash zip paths compatible with
    Windows, Android, CoreELEC, macOS, and Linux Kodi devices.

.EXAMPLE
    .\build-repo.ps1 -GithubUser "yourgithubname" -RepoName "fel-kodi-repo"
#>
param(
    [string]$GithubUser = "YOUR_GITHUB_USERNAME",
    [string]$RepoName = "fel-kodi-repo",
    [string]$RepoId = "repository.felmel",
    [string]$RepoDisplayName = "FEL/MEL & Rivulet Repository",
    [string]$RepoVersion = "1.0.0",
    [string]$ProviderName = "FEL/MEL"
)

$ErrorActionPreference = "Stop"
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem

$RootDir     = Split-Path -Parent $MyInvocation.MyCommand.Path
$IncomingDir = Join-Path $RootDir "incoming"
$ZipsDir     = Join-Path $RootDir "zips"
$Utf8NoBom   = New-Object System.Text.UTF8Encoding($false)

$BaseUrl = "https://$GithubUser.github.io/$RepoName"

function Write-Utf8File([string]$Path, [string]$Text) {
    $parent = Split-Path -Parent $Path
    if ($parent -and -not (Test-Path $parent)) {
        New-Item -ItemType Directory -Force -Path $parent | Out-Null
    }
    [System.IO.File]::WriteAllText($Path, $Text, $Utf8NoBom)
}

function Compare-AddonVersion([string]$a, [string]$b) {
    try {
        $va = [version]($a -replace '[^0-9\.]', '')
        $vb = [version]($b -replace '[^0-9\.]', '')
        return $va.CompareTo($vb)
    } catch {
        return [string]::Compare($a, $b, $true)
    }
}

function New-PosixZipFromFolder([string]$FolderPath, [string]$RootEntryName, [string]$OutZipPath) {
    if (Test-Path $OutZipPath) { Remove-Item -Force $OutZipPath }
    $outParent = Split-Path -Parent $OutZipPath
    if (-not (Test-Path $outParent)) { New-Item -ItemType Directory -Force -Path $outParent | Out-Null }

    $fs = [System.IO.File]::Open($OutZipPath, [System.IO.FileMode]::Create)
    try {
        $archive = New-Object System.IO.Compression.ZipArchive($fs, [System.IO.Compression.ZipArchiveMode]::Create, $false)
        try {
            $files = Get-ChildItem -Path $FolderPath -Recurse -File
            foreach ($file in $files) {
                $rel = $file.FullName.Substring($FolderPath.Length).TrimStart('\', '/').Replace('\', '/')
                $entryName = "$RootEntryName/$rel"
                $entry = $archive.CreateEntry($entryName, [System.IO.Compression.CompressionLevel]::Optimal)
                $inStream = [System.IO.File]::OpenRead($file.FullName)
                $outStream = $entry.Open()
                try {
                    $inStream.CopyTo($outStream)
                } finally {
                    $outStream.Dispose()
                    $inStream.Dispose()
                }
            }
        } finally {
            $archive.Dispose()
        }
    } finally {
        $fs.Dispose()
    }
}

Write-Host "Building Kodi repository for: $BaseUrl/" -ForegroundColor Cyan

# Clean previous generated zips/output
if (Test-Path $ZipsDir) { Remove-Item -Recurse -Force $ZipsDir }
New-Item -ItemType Directory -Force -Path $ZipsDir | Out-Null
Get-ChildItem -Path $RootDir -Filter "$RepoId-*.zip" -File | Remove-Item -Force

# 1. Build repository add-on XML
$escapedName = [System.Security.SecurityElement]::Escape($RepoDisplayName)
$escapedProvider = [System.Security.SecurityElement]::Escape($ProviderName)
$repoAddonXml = @"
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<addon id="$RepoId" name="$escapedName" version="$RepoVersion" provider-name="$escapedProvider">
    <requires>
        <import addon="xbmc.addon" version="12.0.0"/>
    </requires>
    <extension point="xbmc.addon.repository" name="$escapedName">
        <dir>
            <info compressed="false">$BaseUrl/zips/addons.xml</info>
            <checksum>$BaseUrl/zips/addons.xml.md5</checksum>
            <datadir zip="true">$BaseUrl/zips/</datadir>
        </dir>
    </extension>
    <extension point="xbmc.addon.metadata">
        <summary lang="en_GB">FEL Cinema, MEL Cinema, FEL/MEL TV, Rivulet &amp; SpeedTest Pro</summary>
        <description lang="en_GB">Shareable Kodi repository hosting FEL Cinema, MEL Cinema, FEL/MEL TV, Rivulet, and SpeedTest Pro.</description>
        <platform>all</platform>
    </extension>
</addon>
"@.Trim() + "`n"

$repoSrcDir = Join-Path $RootDir $RepoId
if (Test-Path $repoSrcDir) { Remove-Item -Recurse -Force $repoSrcDir }
New-Item -ItemType Directory -Force -Path $repoSrcDir | Out-Null
Write-Utf8File (Join-Path $repoSrcDir "addon.xml") $repoAddonXml

$repoZipName    = "$RepoId-$RepoVersion.zip"
$repoRootZip    = Join-Path $RootDir $repoZipName
$repoZipsSubdir = Join-Path $ZipsDir $RepoId
$repoZipsZip    = Join-Path $repoZipsSubdir $repoZipName

New-PosixZipFromFolder -FolderPath $repoSrcDir -RootEntryName $RepoId -OutZipPath $repoRootZip
New-PosixZipFromFolder -FolderPath $repoSrcDir -RootEntryName $RepoId -OutZipPath $repoZipsZip
Write-Utf8File (Join-Path $repoZipsSubdir "addon.xml") $repoAddonXml

# 2. Scan incoming/*.zip and select the newest version per add-on ID
$selectedAddons = @{}
$zipFiles = Get-ChildItem -Path $IncomingDir -Filter "*.zip" -File | Sort-Object Name

foreach ($zf in $zipFiles) {
    $zip = [System.IO.Compression.ZipFile]::OpenRead($zf.FullName)
    try {
        $addonXmlEntry = $zip.Entries | Where-Object {
            ($_.FullName -replace '\\', '/') -match '^[^/]+/addon\.xml$'
        } | Select-Object -First 1

        if (-not $addonXmlEntry) {
            Write-Warning "Skipping $($zf.Name): no <addon-id>/addon.xml found."
            continue
        }

        $sr = New-Object System.IO.StreamReader($addonXmlEntry.Open(), [System.Text.Encoding]::UTF8)
        $xmlText = $sr.ReadToEnd()
        $sr.Close()

        [xml]$doc = $xmlText
        $addonNode = $doc.addon
        $id      = $addonNode.id
        $version = $addonNode.version
        $name    = $addonNode.name
        $topDir  = ($addonXmlEntry.FullName -replace '\\', '/').Split('/')[0]

        if (-not $id -or -not $version) {
            Write-Warning "Skipping $($zf.Name): missing id or version in addon.xml."
            continue
        }

        $keep = $true
        if ($selectedAddons.ContainsKey($id)) {
            if ((Compare-AddonVersion $version $selectedAddons[$id].Version) -le 0) {
                $keep = $false
            }
        }

        if ($keep) {
            $selectedAddons[$id] = @{
                Id      = $id
                Version = $version
                Name    = $name
                TopDir  = $topDir
                ZipPath = $zf.FullName
                XmlText = $xmlText
                Doc     = $doc
            }
        }
    } finally {
        $zip.Dispose()
    }
}

# 3. Copy zips + extract assets into zips/<id>/ and collect XML blocks
$addonXmlBlocks = New-Object System.Collections.Generic.List[string]

function Strip-XmlHeader([string]$text) {
    return ($text -replace '^\uFEFF?\s*<\?xml[^?]*\?>\s*', '').Trim()
}

$addonXmlBlocks.Add((Strip-XmlHeader $repoAddonXml))

foreach ($id in ($selectedAddons.Keys | Sort-Object)) {
    $item = $selectedAddons[$id]
    $destDir = Join-Path $ZipsDir $id
    New-Item -ItemType Directory -Force -Path $destDir | Out-Null

    $targetZipName = "$($item.Id)-$($item.Version).zip"
    Copy-Item -Path $item.ZipPath -Destination (Join-Path $destDir $targetZipName) -Force
    Write-Utf8File (Join-Path $destDir "addon.xml") $item.XmlText

    # Extract declared assets (icon, fanart, screenshots) so Kodi shows artwork before install
    $assetRelPaths = @()
    $assetsNodes = $item.Doc.SelectNodes("//assets/*")
    foreach ($an in $assetsNodes) {
        if ($an.InnerText) {
            $assetRelPaths += ($an.InnerText.Trim() -replace '\\', '/')
        }
    }

    if ($assetRelPaths.Count -gt 0) {
        $zip = [System.IO.Compression.ZipFile]::OpenRead($item.ZipPath)
        try {
            foreach ($rel in $assetRelPaths) {
                $expectedEntry = "$($item.TopDir)/$rel"
                $entry = $zip.Entries | Where-Object { ($_.FullName -replace '\\', '/') -eq $expectedEntry } | Select-Object -First 1
                if ($entry) {
                    $outAsset = Join-Path $destDir ($rel -replace '/', '\')
                    $outAssetParent = Split-Path -Parent $outAsset
                    if (-not (Test-Path $outAssetParent)) {
                        New-Item -ItemType Directory -Force -Path $outAssetParent | Out-Null
                    }
                    [System.IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $outAsset, $true)
                }
            }
        } finally {
            $zip.Dispose()
        }
    }

    $addonXmlBlocks.Add((Strip-XmlHeader $item.XmlText))
    Write-Host "  + $($item.Name) ($($item.Id) v$($item.Version)) -> zips/$id/$targetZipName" -ForegroundColor Green
}

# 4. Generate zips/addons.xml and zips/addons.xml.md5
$addonsXmlContent = "<?xml version=`"1.0`" encoding=`"UTF-8`" standalone=`"yes`"?>`n<addons>`n" +
    ($addonXmlBlocks -join "`n") + "`n</addons>`n"

$addonsXmlPath = Join-Path $ZipsDir "addons.xml"
Write-Utf8File $addonsXmlPath $addonsXmlContent

$md5 = [System.Security.Cryptography.MD5]::Create()
try {
    $xmlBytes = [System.IO.File]::ReadAllBytes($addonsXmlPath)
    $hashBytes = $md5.ComputeHash($xmlBytes)
    $md5Hex = ([System.BitConverter]::ToString($hashBytes) -replace '-', '').ToLowerInvariant()
} finally {
    $md5.Dispose()
}
Write-Utf8File (Join-Path $ZipsDir "addons.xml.md5") $md5Hex

# 5. Generate root index.html (Kodi File Manager looks for <a href="...zip">)
$addonListHtml = ($selectedAddons.Keys | Sort-Object | ForEach-Object {
    $i = $selectedAddons[$_]
    "    <li><strong>$([System.Security.SecurityElement]::Escape($i.Name))</strong> (<code>$($i.Id)</code> v$($i.Version))</li>"
}) -join "`n"

$indexHtml = @"
<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="UTF-8">
  <title>$escapedName</title>
  <style>
    body { font-family: system-ui, -apple-system, sans-serif; max-width: 720px; margin: 40px auto; padding: 0 16px; line-height: 1.6; }
    code { background: #f2f2f2; padding: 2px 6px; border-radius: 4px; }
    a.zip { display: inline-block; font-size: 1.1em; font-weight: 600; margin: 12px 0; }
  </style>
</head>
<body>
  <h1>$escapedName</h1>
  <p>Add this URL as a source in Kodi File Manager:</p>
  <p><code>$BaseUrl/</code></p>
  <p><a href="$repoZipName">$repoZipName</a></p>
  <h2>Included Add-ons</h2>
  <ul>
$addonListHtml
  </ul>
</body>
</html>
"@
Write-Utf8File (Join-Path $RootDir "index.html") $indexHtml

# 6. Create .nojekyll for GitHub Pages
Write-Utf8File (Join-Path $RootDir ".nojekyll") ""

Write-Host ""
Write-Host "Done! Repository built successfully." -ForegroundColor Cyan
Write-Host "  Root installer zip : $repoRootZip"
Write-Host "  addons.xml MD5     : $md5Hex"
if ($GithubUser -eq "YOUR_GITHUB_USERNAME") {
    Write-Host "  NOTE: Re-run with your real GitHub username before uploading:" -ForegroundColor Yellow
    Write-Host "        .\build-repo.ps1 -GithubUser `"YOURNAME`" -RepoName `"$RepoName`"" -ForegroundColor Yellow
} else {
    Write-Host "  Shareable Kodi URL : $BaseUrl/" -ForegroundColor Green
}
