<#
.SYNOPSIS
    Restores project-file metadata that a NuGet package update rewrites and that the repository
    requires to stay in a fixed form.

.DESCRIPTION
    An update through NuGet regenerates every Reference element it touches and discards children
    it does not model, and a Visual Studio publish writes a machine-specific PublishUrl. Two
    deterministic rules undo that damage:
      - A System.Linq.AsyncEnumerable Reference carries an Aliases child naming
        SystemLinqAsyncEnumerable (issue #973); without it the build reports CS0433 and CS0121.
      - A PublishUrl holding an absolute Windows user-profile path becomes the relative publish
        folder, which the repository hygiene guard requires.
    Both rules are idempotent and change only the matched element.

    Exported functions:
      - Restore-ProjectMetadata
      - Invoke-SolutionProjectMetadataRestore
#>

Set-StrictMode -Version Latest

$script:AliasName = 'SystemLinqAsyncEnumerable'
$script:AliasReferencePattern = '(?s)(<Reference Include="System\.Linq\.AsyncEnumerable,[^>]*?>)(.*?)(</Reference>)'
$script:UserProfilePublishUrlPattern = '(<PublishUrl>)[A-Za-z]:[\\/]Users[\\/][^<]*(</PublishUrl>)'

function Restore-ProjectMetadata {
    <#
    .SYNOPSIS
        Returns project-file text with the alias and publish-folder rules applied.
    .PARAMETER ProjectText
        The project file text.
    .OUTPUTS
        An object carrying the resulting Text and the names of the rules that changed it.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory = $true)][AllowEmptyString()][string]$ProjectText)

    $rule = [System.Collections.Generic.List[string]]::new()

    # The alias is inserted directly after HintPath, where the repository already carries it.
    $aliased = [regex]::Replace($ProjectText, $script:AliasReferencePattern, {
            param($match)
            $body = $match.Groups[2].Value
            if ($body.Contains('<Aliases>')) { return $match.Value }
            $hint = [regex]::Match($body, '</HintPath>')
            if (-not $hint.Success) { return $match.Value }
            $indent = [regex]::Match($body, '(?<=\r?\n)[ \t]*(?=<HintPath>)').Value
            $newline = if ($body.Contains("`r`n")) { "`r`n" } else { "`n" }
            $insert = $newline + $indent + '<Aliases>' + $script:AliasName + '</Aliases>'
            $body = $body.Insert($hint.Index + $hint.Length, $insert)
            return $match.Groups[1].Value + $body + $match.Groups[3].Value
        })
    if ($aliased -cne $ProjectText) { $rule.Add('AsyncEnumerableAlias') }

    $published = [regex]::Replace($aliased, $script:UserProfilePublishUrlPattern,
        ('${1}publish' + [char]92 + '${2}'))
    if ($published -cne $aliased) { $rule.Add('PublishUrl') }

    [pscustomobject]@{
        PSTypeName = 'ProjectMetadataRestore.Result'
        Text       = $published
        Rule       = $rule.ToArray()
    }
}

function Invoke-SolutionProjectMetadataRestore {
    <#
    .SYNOPSIS
        Applies Restore-ProjectMetadata to every project file in a tree.
    .DESCRIPTION
        Discovery, reading and writing are supplied as delegates so the pass runs in memory. A
        text in ProjectTextOverride replaces the text the reader returns. Only changed text is
        written, and only when ShouldProcess approves.
    .OUTPUTS
        An object carrying ChangedPath and a Repair record per changed project.
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][scriptblock]$DirectoryLister,
        [Parameter(Mandatory = $true)][scriptblock]$TextReader,
        [Parameter(Mandatory = $true)][scriptblock]$TextWriter,
        [ValidateNotNull()][hashtable]$ProjectTextOverride = @{}
    )

    $excluded = @('packages', 'bin', 'obj', 'node_modules')
    $changed = [System.Collections.Generic.List[string]]::new()
    $repair = [System.Collections.Generic.List[pscustomobject]]::new()

    # Only project files outside restore and build output directories are examined.
    $projectPath = @(& $DirectoryLister | Where-Object { $null -ne $_ } | ForEach-Object { [string]$_ } |
            Where-Object {
                [string]::Equals([System.IO.Path]::GetExtension($_), '.csproj', [System.StringComparison]::OrdinalIgnoreCase) -and
                @($_.Replace([char]92, [char]47).Split([char]47) | Select-Object -SkipLast 1 |
                        Where-Object { $excluded -contains $_ }).Count -eq 0
            } | Sort-Object)

    foreach ($path in $projectPath) {
        $original = if ($ProjectTextOverride.ContainsKey($path)) { [string]$ProjectTextOverride[$path] } else { [string](& $TextReader $path) }
        $result = Restore-ProjectMetadata -ProjectText $original
        if ($result.Text -ceq $original) { continue }
        if ($PSCmdlet.ShouldProcess($path, 'Restore project metadata')) {
            & $TextWriter $path $result.Text
        }
        $changed.Add($path)
        $repair.Add([pscustomobject]@{ Path = $path; Rule = $result.Rule })
    }

    [pscustomobject]@{
        PSTypeName  = 'ProjectMetadataRestore.SolutionResult'
        ChangedPath = $changed.ToArray()
        Repair      = $repair.ToArray()
    }
}

Export-ModuleMember -Function @(
    'Restore-ProjectMetadata',
    'Invoke-SolutionProjectMetadataRestore'
)
