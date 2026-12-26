Set-StrictMode -Version Latest

BeforeAll {
    $script:RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '../../..')).Path
    Import-Module (Join-Path $script:RepoRoot 'scripts/dependencies/ProjectMetadataRestore.psm1') -Force

    # Fixtures are in-memory strings; the module is the only file read and nothing is written.
    $script:Bs = [string][char]92
    $script:AsyncReference = @(
        '    <Reference Include="System.Linq.AsyncEnumerable, Version=11.0.1.0, Culture=neutral, PublicKeyToken=b03f5f7f11d50a3a">',
        ('      <HintPath>..' + $script:Bs + 'packages' + $script:Bs + 'System.Linq.AsyncEnumerable.11.0.1' + $script:Bs + 'lib' + $script:Bs + 'net462' + $script:Bs + 'System.Linq.AsyncEnumerable.dll</HintPath>'),
        '      <Private>True</Private>',
        '    </Reference>'
    ) -join "`r`n"
}

Describe 'Restore-ProjectMetadata' {
    It 'adds the alias to an AsyncEnumerable Reference that lost it' {
        $result = Restore-ProjectMetadata -ProjectText $script:AsyncReference

        $result.Text | Should -Match '</HintPath>\r\n      <Aliases>SystemLinqAsyncEnumerable</Aliases>\r\n      <Private>'
        $result.Rule | Should -Contain 'AsyncEnumerableAlias'
    }

    It 'leaves a Reference that already carries the alias unchanged' {
        $once = (Restore-ProjectMetadata -ProjectText $script:AsyncReference).Text

        $twice = Restore-ProjectMetadata -ProjectText $once

        $twice.Text | Should -BeExactly $once
        @($twice.Rule).Count | Should -Be 0
    }

    It 'replaces a user-profile PublishUrl with the relative publish folder' {
        $text = '<PublishUrl>C:' + $script:Bs + 'Users' + $script:Bs + 'someone' + $script:Bs + 'TM' + $script:Bs + '</PublishUrl>'

        $result = Restore-ProjectMetadata -ProjectText $text

        $result.Text | Should -BeExactly ('<PublishUrl>publish' + $script:Bs + '</PublishUrl>')
        $result.Rule | Should -Contain 'PublishUrl'
    }

    It 'does not change a relative PublishUrl or unrelated references' {
        $text = '<PublishUrl>publish' + $script:Bs + '</PublishUrl><Reference Include="Other, Version=1.0.0.0" />'

        (Restore-ProjectMetadata -ProjectText $text).Text | Should -BeExactly $text
    }
}

Describe 'Invoke-SolutionProjectMetadataRestore' {
    It 'writes only changed project files outside output directories' {
        $store = @{ 'A/A.csproj' = $script:AsyncReference; 'B/B.csproj' = '<Project />'; 'packages/X/X.csproj' = $script:AsyncReference }
        $written = @{}
        $lister = { @('A/A.csproj', 'B/B.csproj', 'packages/X/X.csproj') }.GetNewClosure()
        $reader = { param($Path) $store[$Path] }.GetNewClosure()
        $writer = { param($Path, $Text) $written[$Path] = $Text }.GetNewClosure()

        $result = Invoke-SolutionProjectMetadataRestore -DirectoryLister $lister -TextReader $reader -TextWriter $writer

        @($result.ChangedPath) | Should -Be @('A/A.csproj')
        $written.Keys | Should -Be @('A/A.csproj')
    }
}
