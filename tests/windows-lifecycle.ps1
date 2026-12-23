#Requires -Version 5.1
param([switch]$CheckDefaultInstall)
$ErrorActionPreference = 'Stop'
$repo = (Get-Item -LiteralPath $PSScriptRoot).Parent.FullName
$parent = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
$name = 'lobster-test-' + [guid]::NewGuid().ToString('N')
$scratch = Join-Path $parent $name
$source = Join-Path $scratch 'source'
$install = Join-Path $scratch 'install & launch'
$ps5 = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$utf8 = New-Object System.Text.UTF8Encoding($false)

function Run-Script([string]$Script, [string[]]$Arguments, [bool]$ExpectSuccess=$true) {
    & $ps5 -NoProfile -ExecutionPolicy Bypass -File $Script @Arguments
    if (($LASTEXITCODE -eq 0) -ne $ExpectSuccess) { throw "$Script returned $LASTEXITCODE." }
}
function Current-Release {
    (Get-Content -LiteralPath (Join-Path $install '.mmm-lobster.json') -Raw | ConvertFrom-Json).release
}

try {
    [void][IO.Directory]::CreateDirectory($source)
    foreach ($file in @('install.ps1','update.ps1','uninstall.ps1','windows-run.ps1')) {
        Copy-Item -LiteralPath (Join-Path $repo $file) -Destination $source
    }
    foreach ($file in @('lobster_sources.py','lobster_runtime.py','lobster-progress.lua')) {
        [IO.File]::WriteAllText((Join-Path $source $file), '# fixture', $utf8)
    }
    $program = Join-Path $source 'lobster.sh'
    [IO.File]::WriteAllText($program, @'
#!/bin/sh
if [ "$1" = --version ]; then echo "Lobster Version: fixture"; exit; fi
test -f "$LOBSTER_WINDOWS_UPDATE" || exit 1
"$LOBSTER_PYTHON" -c 'import sys; sys.exit(sys.version_info < (3,8))' || exit 2
test "$1" = '--json' && test "$2" = 'Laurel & Hardy' && test "$#" -eq 2 || exit 3
exit 17
'@, $utf8)
    Run-Script (Join-Path $source 'install.ps1') @('-InstallDir',$install,'-NoPath','-SkipDependencies')
    $marker = Join-Path $install '.mmm-lobster.json'
    $legacy = [IO.File]::ReadAllText($marker).Replace('saifandhappy/lobster','misterrre/lobster')
    [IO.File]::WriteAllText($marker, $legacy, $utf8)
    Run-Script (Join-Path $source 'install.ps1') @('-InstallDir',$install,'-NoPath','-SkipDependencies')
    if ((Get-Content -LiteralPath $marker -Raw | ConvertFrom-Json).product -cne 'saifandhappy/lobster') {
        throw 'Legacy migration failed.'
    }
    $original = Current-Release
    & (Join-Path $install 'lobster.cmd') --json 'Laurel & Hardy'
    if ($LASTEXITCODE -ne 17) { throw "The Windows launcher returned $LASTEXITCODE." }
    $update = Join-Path $install 'update.ps1'
    & (Join-Path $install 'lobster-update.cmd') -SourceDirectory $source
    if ($LASTEXITCODE) { throw 'The update command failed.' }
    if ((Current-Release) -ne $original) { throw 'An identical update created another release.' }
    [IO.File]::AppendAllText($program, "`n# second release`n", $utf8)
    Run-Script $update @('-SourceDirectory',$source)
    $second = Current-Release
    if ($second -eq $original) { throw 'An updated script was not activated.' }
    Run-Script $update @('-Rollback')
    if ([IO.File]::ReadAllText((Join-Path (Join-Path $install (Current-Release)) 'lobster.sh')) -match 'second release') {
        throw 'Rollback did not restore the previous script.'
    }
    Run-Script $update @('-SourceDirectory',$source)
    $second = Current-Release
    [IO.File]::WriteAllText((Join-Path $source 'lobster_runtime.py'), 'invalid syntax', $utf8)
    Run-Script $update @('-SourceDirectory',$source) $false
    if ((Current-Release) -ne $second) { throw 'Bad Python was activated.' }
    Remove-Item -LiteralPath (Join-Path $source 'lobster_runtime.py')
    Run-Script $update @('-SourceDirectory',$source) $false
    if ((Current-Release) -ne $second) { throw 'A failed update changed the active release.' }
    & (Join-Path $install 'lobster.cmd') --json 'Laurel & Hardy'
    if ($LASTEXITCODE -ne 17) { throw 'The prior installation stopped working after a failed update.' }

    # Exercise the actual shell -> PowerShell updater using a local Git remote.
    foreach ($file in @('lobster.sh','lobster_sources.py','lobster_runtime.py','lobster-progress.lua')) {
        Copy-Item -LiteralPath (Join-Path $repo $file) -Destination $source -Force
    }
    [void][IO.Directory]::CreateDirectory((Join-Path $source 'scripts'))
    foreach ($file in @('.gitattributes','install.sh','update.sh','uninstall.sh','scripts/lifecycle.py')) {
        Copy-Item -LiteralPath (Join-Path $repo $file) -Destination (Join-Path $source $file)
    }
    & python.exe (Join-Path $repo 'scripts/manifest.py') $source
    if ($LASTEXITCODE) { throw 'Could not prepare test checksums.' }
    & git.exe -C $source init -q -b main
    & git.exe -C $source add .
    & git.exe -C $source -c user.email=test@example.invalid -c user.name=LobsterTest commit -qm fixture
    if ($LASTEXITCODE) { throw 'Could not create the test remote.' }
    Run-Script $update @('-SourceDirectory',$source)
    $fixtureUrl = ([uri]::new("$source\")).AbsoluteUri
    $env:GIT_CONFIG_COUNT = 1
    $env:GIT_CONFIG_KEY_0 = "url.$fixtureUrl.insteadOf"
    $env:GIT_CONFIG_VALUE_0 = 'https://github.com/saifandhappy/lobster.git'
    $env:LOBSTER_MANIFEST_SHA256 = 'wrong'
    Run-Script $update @() $false
    $env:LOBSTER_MANIFEST_SHA256 = (Get-FileHash -LiteralPath (Join-Path $source 'release.sha256')).Hash
    & (Join-Path $install 'lobster.cmd') --update
    if ($LASTEXITCODE) { throw 'Updating through the normal CLI failed.' }
    & (Join-Path $install 'lobster.cmd') --version
    if ($LASTEXITCODE) { throw 'The updated CLI failed to launch.' }
    $keep = Join-Path $install 'my-notes.txt'
    [IO.File]::WriteAllText($keep, 'A user file.', $utf8)
    & (Join-Path $install 'lobster-uninstall.cmd')
    if ($LASTEXITCODE) { throw 'The uninstall command failed.' }
    Run-Script (Join-Path $repo 'uninstall.ps1') @('-InstallDir',$install)
    if (!(Test-Path -LiteralPath $keep) -or @(Get-ChildItem -LiteralPath $install -Force).Count -ne 1) {
        throw 'Uninstall did not leave exactly the unrelated user file.'
    }
    # The existing platform workflow uses this entry point. Run the full
    # install only on a hosted disposable runner with package management.
    $hosted = $env:RUNNER_ENVIRONMENT -eq 'github-hosted' -and $env:GITHUB_ACTIONS -eq 'true'
    $canInstall = (Get-Command winget.exe -ErrorAction SilentlyContinue) -or (Get-Command scoop.cmd -ErrorAction SilentlyContinue)
    if ($hosted -and !$canInstall -and !$CheckDefaultInstall) {
        Write-Warning 'No package manager available. Skipping the default dependency install.'
    }
    if ($CheckDefaultInstall -or ($hosted -and $canInstall)) {
        # Only for a disposable Windows runner. Exercise real package discovery,
        # the persisted user PATH, and uninstall in a fresh process.
        $clean = Join-Path $scratch 'fresh install'
        $priorPath = $env:Path
        $testPython = (Get-Command python.exe).Source
        try {
            Run-Script (Join-Path $repo 'install.ps1') @('-InstallDir',$clean)
            $env:Path = [Environment]::GetEnvironmentVariable('Path','Machine') + ';' +
                        [Environment]::GetEnvironmentVariable('Path','User')
            $resolved = (Get-Command lobster.cmd -ErrorAction Stop).Source
            if ($resolved -ne (Join-Path $clean 'lobster.cmd')) { throw 'Incorrect persistent PATH.' }
            & $ps5 -NoProfile -Command 'lobster --version; exit $LASTEXITCODE'
            if ($LASTEXITCODE) { throw 'Fresh shell launch failed.' }
            $env:Path += ';' + $priorPath
            & $testPython (Join-Path $repo 'tests/cli-playback.py')
            if ($LASTEXITCODE) { throw 'Windows playback failed.' }
        } finally {
            $env:Path = $priorPath
            Run-Script (Join-Path $repo 'uninstall.ps1') @('-InstallDir',$clean)
        }
        if (([Environment]::GetEnvironmentVariable('Path','User') -split ';') -contains $clean) {
            throw 'Uninstall left the test command on PATH.'
        }
    }
    Write-Host 'Windows lifecycle checks passed.'
} finally {
    if (Test-Path -LiteralPath $scratch) {
        $actual = (Get-Item -LiteralPath $scratch).FullName
        if ($actual -ne [IO.Path]::GetFullPath((Join-Path $parent $name)) -or
            [IO.Path]::GetFileName($actual) -notmatch '^lobster-test-[0-9a-f]{32}$') { throw 'Invalid test cleanup path.' }
        Remove-Item -LiteralPath $actual -Recurse -Force
    }
}
