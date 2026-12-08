# device-scripts

Scripts that a managed Windows device downloads and runs. Copyright Relian Technologies. All rights reserved.

## How it works

A loader, pasted once into your RMM tool, downloads one script from this repo and runs it only when its SHA256 matches the hash you passed. Run loaders as System.

- **Empty hash:** exit 0, nothing downloaded (the off switch). `Invoke-RelianReadJob` and `Invoke-RelianChangeJob` refuse an empty hash with exit 1.
- **Hash mismatch:** exit 1, no retry.
- **URL with userinfo** (`https://user@host`): exit 1 before any download.

## Releases

Each release is one commit on `main` with an annotated tag `vYYYY.MM.DD` (a later release the same day adds `.1`, `.2`, ...). `SHA256SUMS` in each release holds the SHA256 of every other file.

1. Pick a tag and find its commit: `git ls-remote https://github.com/Relian-Tech/device-scripts 'refs/tags/v2026.11.28^{}'`
2. Build URLs on that commit, never on a branch or tag: `https://raw.githubusercontent.com/Relian-Tech/device-scripts/<commit>/<path>`. Below, `<raw>` stands for everything before `<path>`.
3. Take the file's hash from `<raw>/SHA256SUMS` and check it against the bytes:

```
git clone --branch v2026.11.28 --depth 1 https://github.com/Relian-Tech/device-scripts
cd device-scripts && sha256sum -c SHA256SUMS
```

or, for one file in Windows PowerShell:

```
Invoke-WebRequest "<raw>/windows/runner/Invoke-RelianRunner.ps1" -OutFile runner.ps1 -UseBasicParsing
(Get-FileHash runner.ps1 -Algorithm SHA256).Hash.ToLower()
```

## Loaders

### windows/runner/Invoke-RelianRunner.ps1

Runs one package from `windows/packages/<name>/Invoke-<Name>.ps1` once, with a progress dialog.

- `-PackageUrl`, `-PackageSha256`: the package and its hash.
- `-ToolkitUrl`, `-ToolkitSha256`, `-BrandPackUrl`, `-BrandPackSha256`: the PSAppDeployToolkit 4.1.8 zip and the dialog pack zip, content-addressed at `https://relianpub.blob.core.windows.net/pub/sec/` (each file name ends with its SHA256).
- `-Action`: `Install`, `Update`, `Repair`, `Reinstall` or `Uninstall`.
- `-PinVersion`: the version or pin the package expects.
- `-PackageArguments` (optional): base64 of a flat JSON object of string values, made with `printf '%s' '{"Key":"Value"}' | base64 -w0`. Never put a secret here.

Exit 0 success or empty hash, 1 failure, 130 cancelled.

```
-PackageUrl "<raw>/windows/packages/7-zip/Invoke-7Zip.ps1" -PackageSha256 "<sha256>" -ToolkitUrl "<toolkit-url>" -ToolkitSha256 "<toolkit-sha256>" -BrandPackUrl "<brand-url>" -BrandPackSha256 "<brand-sha256>" -Action "Install" -PinVersion "26.04.00.0"
```

### windows/runner/Invoke-RelianJob.ps1

Runs a recurring job from `windows/jobs/` or an inventory collector from `windows/collectors/`, cached on the device after the first download.

- `-ModuleUrl`, `-ModuleSha256`: the module and its hash.
- `-ReportOnly` (optional): detect drift and change nothing.

Exit 0 healthy or fixed, 1 drift under `-ReportOnly`, 2 failed.

### windows/runner/Invoke-RelianReadJob.ps1

Runs one read-only job from `windows/read/<job>/Invoke-<Name>.ps1`.

- `-PackageUrl`: on a 40-hex commit. `-PackageSha256`: 64 lowercase hex characters.
- `-Job`: the `<job>` folder name. `-JobArguments`: base64 of a flat JSON object of strings. `-RequestId`: 32 lowercase hex characters.

It prints one JSON line of at most 8000 bytes.

### windows/runner/Invoke-RelianChangeJob.ps1

Runs one job that changes the device, from `windows/change/<job>/Invoke-<Name>.ps1`, such as `uninstall-app`. Same parameters and result line as `Invoke-RelianReadJob`, plus `-TimeoutSeconds` (optional, 120 to 3600, default 120). It refuses a `windows/read/` job, and `Invoke-RelianReadJob` refuses a `windows/change/` job.
