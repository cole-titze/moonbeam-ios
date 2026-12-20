# Moonbeam

## Branches

Everything reaches `main` through `dev`: feature and fix PRs target `dev`, and `main` only takes a `dev` → `main` PR (the required **Source branch** check fails any other PR into `main`). "Ship to main" means both steps.

## After merging into dev or main

Every push to `dev` or `main` runs the TestFlight workflow (`.github/workflows/testflight.yml`), which uploads a build whose build number is that workflow's run number (`CURRENT_PROJECT_VERSION=${{ github.run_number }}`). `dev` uploads to **Moonbeam Dev**, `main` to **Moonbeam**.

After merging a PR, always tell the user the build number to look for in TestFlight:

```sh
gh run list -R cole-titze/moonbeam-ios --workflow testflight.yml --limit 5 \
  --json number,headBranch,headSha,status,conclusion
```

Match the run to the merge commit's SHA and report its `number` along with the app (Moonbeam Dev or Moonbeam).
