# Pester smoke test for {{PROJECT_NAME}}

Describe '{{PROJECT_NAME}}' {
    It 'runs cleanly in dry-run mode' {
        $scriptPath = Join-Path $PSScriptRoot '..\src\main.ps1'
        $output = & $scriptPath -DryRun
        $LASTEXITCODE | Should -Be 0
        $output | Should -Match '{{PROJECT_NAME}}'
    }
}
