# Contributing

Thanks for contributing to OMOP ETL Sweep.

## Workflow

Follow team guidance from the project wiki:

- [Git workflow tutorial](https://dev.azure.com/who-umc/Research/_wiki/wikis/Research.wiki/6648/Git-workflow-tutorial)

Before opening a PR:

```bash
git fetch origin main
git merge origin/main
```

If conflicts occur:

```bash
git add .
git commit -m "chore: solve merge conflicts with main"
git push
```

## Pull Request Checklist

1. Keep changes scoped and describe the impact in the PR description.
2. Run tests and quality checks before pushing.
3. Update documentation when behavior, configuration, or release process changes.
4. Link relevant work items in Azure DevOps.

## Required Local Checks

```powershell
Rscript -e "renv::activate(); testthat::test_dir('tests/testthat')"
Rscript scripts/quality/format_r.R --check
Rscript scripts/quality/lint_r.R --check
```

## Release-Related Changes

If your PR affects release behavior, also update:

1. `CHANGELOG.md`
2. `docs/RELEASES.md`
3. `scripts/release.ps1` (if process changes)
