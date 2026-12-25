# Making a GuildaOS release (maintainers, W10)

This guide is for the person who publishes GuildaOS. To install or update it, see
[install-and-update.md](install-and-update.md). The design is in
[ADR-0019](../../decisions/0019-release.md).

## 1. Prepare the version

1. Choose the version: `MAJOR.MINOR.PATCH`, or a pre-release such as `1.0.0-rc.2`.
2. Write it into every package file:

   ```powershell
   Import-Module ./tools/release/Guilda.Release.psm1
   Set-GuildaVersion -Version 1.0.0-rc.2 -WhatIf   # lists the files it would change
   Set-GuildaVersion -Version 1.0.0-rc.2
   ```

   It updates `VERSION`, the Python, Rust, npm, Tauri, .NET and PowerShell files and the lock files, each in
   its own format.
3. In `CHANGELOG.md`, move the `Unreleased` entries under `## [1.0.0-rc.2] - <date>`. The build refuses a
   version without a changelog section, because that section becomes the release notes.
4. If you want newer Python dependencies in this release, run
   `pwsh tools/release/Update-GuildaWheelhouseLock.ps1 -Upgrade` and review the diff
   ([ADR-0020](../../decisions/0020-supply-chain.md)). Merge any pending Dependabot pull requests you want.
5. Run `pwsh ./build.ps1`, commit, push, and wait for CI to pass.

## 2. Try the bundle locally (Windows)

```powershell
./tools/release/Build-GuildaRelease.ps1 -Out out/release            # components, stage, complete
```

This needs the .NET 10 SDK, Node 22, Rust and Python of the target version. The result is in
`out/release`: the zip, `SHA256SUMS` and `release-notes.md`. Install it in the VM with
`Install-GuildaOS.ps1 -WhatIf`, then for real.

## 3. Tag: CI makes a draft

```powershell
git tag v1.0.0-rc.2
git push origin v1.0.0-rc.2
```

The **release** workflow (`.github/workflows/release.yml`):

1. checks that the tag matches `VERSION`;
2. runs every test;
3. builds and stages the bundle;
4. signs it, if signing is set up (section 4);
5. writes the manifest, the zip and `SHA256SUMS`;
6. makes a CycloneDX SBOM;
7. attests the zip and the SBOM;
8. creates a **draft** GitHub release with the zip, `SHA256SUMS` and the SBOM.

Nothing is public yet. Open the draft, check the notes and the files, try the zip in the VM, then press
**Publish**. A version with a label (`-rc.N`) is marked as a pre-release.

You can also run the workflow by hand ("Run workflow"). It then builds and uploads the bundle as a workflow
artifact, without a release.

**Without pushing a tag yourself.** The AI's sessions work on `claude/**` branches and cannot push tags. When
one of them pushes a version bump (a change to `VERSION`, or to the workflow itself), the workflow builds and tests as above, then
creates the tag `vVERSION` on that commit with its own token and makes the same draft. An existing tag is
never moved (the run fails instead) and an existing release is left alone. You still review the draft and
press **Publish**.

Recommended once: in **Settings → Environments → release**, add yourself as a required reviewer and limit
the environment to tags `v*` and the branches `claude/**`. Every release job then waits for your approval.

## 4. Code signing with Azure Artifact Signing (once)

The workflow can sign GuildaOS's own binaries and scripts with
[Azure Artifact Signing](https://learn.microsoft.com/azure/artifact-signing/). It stays off until you set
it up. These steps need your identity and payment details, so they are yours to do, not the automation's.

Facts checked on 2026-12-10 ([verification log](../../verification/2026-12-w10.md)):

- **Who can sign up.** For Public Trust certificates, organizations in the EU (and the US, Canada, the UK
  and other listed countries) can sign up. Individuals can sign up only in the US and Canada.
- **Subscription.** You need an Azure pay-as-you-go or Enterprise Agreement subscription.
- **Validation time.** Identity validation takes 1 to 30 business days.
- **No EV certificates.** SmartScreen reputation builds up for each signed file.
- **Price.** Check it on the Azure pricing page before you start; it could not be checked here.

Steps, in the Azure portal. The exact menu and role names can change, so follow the
[quickstart](https://learn.microsoft.com/azure/artifact-signing/quickstart) where they differ.

1. In your subscription, **register the resource provider** `Microsoft.CodeSigning`.
2. **Create an Artifact Signing account.** The region decides the endpoint, for example
   `https://weu.codesigning.azure.net` for West Europe.
3. Give yourself the **Identity Verifier** role on the account, and send an **identity validation** request
   for **Public Trust**, as your organization. Wait for it to be approved.
4. **Create a certificate profile** of type Public Trust, using the validated identity.
5. Create an **app registration** in Microsoft Entra ID, with no client secret. Add a **federated
   credential** for GitHub Actions:
   - organization `lofonollscp-creator`, repository `GuildaPC`;
   - entity type **Environment**, name `release`.

   Only the `release` job can then sign in, and no password is ever stored.
6. On the certificate profile, give that app the **Certificate Profile Signer** role.
7. In GitHub, **Settings → Secrets and variables → Actions → Variables**, add:

   | Variable | Value |
   |---|---|
   | `AZURE_CLIENT_ID` | the app registration's client ID |
   | `AZURE_TENANT_ID` | your tenant ID |
   | `AZURE_SUBSCRIPTION_ID` | the subscription ID |
   | `ARTIFACT_SIGNING_ENDPOINT` | the endpoint from step 2 |
   | `ARTIFACT_SIGNING_ACCOUNT` | the account name |
   | `ARTIFACT_SIGNING_PROFILE` | the certificate profile name |
   | `GUILDA_SIGNING` | `true` |

   These are IDs, not secrets. The trust comes from the federated credential.

The next tag is then signed and timestamped. The workflow checks every signature before it builds the zip.

Once a signed release is installed, the installer accepts updates only from the same publisher. When
releases are signed, the File Explorer menu can join the bundle (ADR-0015, ADR-0019).

## 5. After publishing

- Check that `guilda update --check` on a VM with the previous version offers the new one.
- Start a new `## [Unreleased]` section in `CHANGELOG.md`.
