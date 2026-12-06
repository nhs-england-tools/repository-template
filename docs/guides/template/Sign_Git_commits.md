# Sign Git commits 📝

- [Sign Git commits 📝](#sign-git-commits-)
  - [Sign with GPG 🔑](#sign-with-gpg-)
    - [Generate GPG key](#generate-gpg-key)
    - [Generate a P-256 key pair in batch mode](#generate-a-p-256-key-pair-in-batch-mode)
    - [Back up, import or remove a GPG key](#back-up-import-or-remove-a-gpg-key)
    - [Configure Git for GPG](#configure-git-for-gpg)
    - [Add the GPG key to GitHub](#add-the-gpg-key-to-github)
    - [Troubleshoot and configure GPG agent](#troubleshoot-and-configure-gpg-agent)
  - [Sign with SSH 🔐](#sign-with-ssh-)
    - [Generate or select an SSH key](#generate-or-select-an-ssh-key)
    - [Configure Git for SSH](#configure-git-for-ssh)
    - [Add the SSH signing key to GitHub](#add-the-ssh-signing-key-to-github)
  - [Verify signing ✅](#verify-signing-)
  - [Signed commits on main 🔏](#signed-commits-on-main-)

This guide covers signing your own commits. The template does not configure
signing on your workstation or manage your keys. Git signs commits locally, and
GitHub verifies signatures made with a key on your account. Choose GPG or SSH.
For how commits on `main` are signed, see
[Signed commits on main](#signed-commits-on-main-). See GitHub's
[commit signature documentation](https://docs.github.com/en/authentication/managing-commit-signature-verification/about-commit-signature-verification)
for account-specific requirements.

> [!WARNING]
>
> A private-key export contains sensitive material. Keep it outside the
> repository, restrict access and protect copies. `git config --global` changes
> signing for all repositories. Choose settings that meet your organisation's
> policy.

## Sign with GPG 🔑

### Generate GPG key

Install [GnuPG](https://www.gnupg.org/download/) first if `gpg --version` is not
available.

1. From your repository, check your Git committer email and list your GPG secret
   keys:

   ```shell
   git config user.email
   gpg --list-secret-keys --keyid-format LONG --fingerprint
   ```

   If you already have an available secret key with signing capability (`S`) and
   the right email, use its primary fingerprint and skip to
   [Configure Git for GPG](#configure-git-for-gpg).

2. To create a key, start the interactive generator:

   ```shell
   gpg --full-generate-key
   ```

   For the NIST P-256 example below, run `gpg --expert --full-generate-key`
   instead. GnuPG can hide that curve in the standard menu.

   - Choose a signing-capable key type allowed by your organisation. For
     example, if your policy calls for NIST P-256, choose **ECC (sign only)**
     and then **NIST P-256**. Choose by label because menu numbers can vary. Git
     signing does not need an encryption subkey.
   - Set and confirm an expiry that meets your policy, for example `1y` for one
     year. `0` means the key does not expire.
   - Enter your name and your Git committer email. Use an email address verified
     on your GitHub account. Confirm the identity before continuing.
   - Enter and confirm a strong passphrase in the GnuPG prompt rather than
     putting it in a command or file.

3. List the key again, replacing `you@example.com` with the email you used:

   ```shell
   gpg --list-secret-keys --keyid-format LONG --fingerprint "you@example.com"
   ```

   Check for `S` on the `sec` (primary key) or `ssb` (subkey) line. For example,
   a P-256 signing key with a one-year expiry might look like this:

   ```text
   sec   nistp256/0123456789ABCDEF 2026-01-01 [SC] [expires: 2027-01-01]
         Key fingerprint = 0123 4567 89AB CDEF 0123  4567 0123 4567 89AB CDEF
   uid                 [ultimate] Your Name <you@example.com>
   ```

   Copy the full primary fingerprint below `sec`, omitting spaces. Use that
   fingerprint, not the key ID after the slash, when configuring Git and
   exporting the public key below.

### Generate a P-256 key pair in batch mode

Use this alternative if you need an ECDSA P-256 primary key and an ECDH P-256
encryption subkey without GnuPG prompts. The encryption subkey is not needed for
Git signing. Use interactive generation for routine personal setup.

> [!WARNING]
>
> The batch parameter file contains the passphrase in plain text. Its file
> permissions do not protect it from shell history or session logging, and
> interrupted execution can leave it on disk. Run this example with a real
> passphrase only if your organisation permits this method and your session does
> not record it. Never commit the edited example or parameter file.

Replace the name, email and passphrase placeholders before running the example.
Use your Git committer email verified on GitHub. `Expire-Date: 0` means the key
does not expire. Set an expiry that meets your policy, such as `1y` for one
year. The quoted `'EOF'` prevents the shell from expanding `$`, backticks and
`$(...)` in the passphrase. GnuPG ignores leading and trailing spaces in the
passphrase.

```shell
(
  set -eu
  USER_NAME="Your Name"
  USER_EMAIL="your.name@example.com"
  key_params="$(mktemp "${TMPDIR:-/tmp}/gpg-key.XXXXXXXX")"
  trap 'rm -- "$key_params"' EXIT
  chmod 600 "$key_params"
  {
    cat <<'EOF'
Key-Type: ECDSA
Key-Curve: nistp256
Subkey-Type: ECDH
Subkey-Curve: nistp256
Expire-Date: 0
Passphrase: replace-with-your-passphrase
EOF
    printf 'Name-Real: %s\nName-Email: %s\n' "$USER_NAME" "$USER_EMAIL"
    echo '%commit'
  } > "$key_params"
  gpg --batch --pinentry-mode loopback --generate-key "$key_params"
)
```

The second curve field is `Subkey-Curve`, not another `Key-Curve`. The exit trap
removes the temporary file on exit, including after a GnuPG error. If a forced
stop leaves the file behind, remove it before leaving the terminal.

List the key and both fingerprints, replacing `your.name@example.com` with the
email you used:

```shell
gpg --list-secret-keys --keyid-format LONG --fingerprint \
  --with-subkey-fingerprint "your.name@example.com"
```

An ECDSA/ECDH key pair from this example might look like this:

```text
sec   nistp256/AAAAAAAAAAAAAAAA YYYY-MM-DD [SCA]
      Key fingerprint = <primary-key-fingerprint>
uid   [ultimate] Your Name <your.name@example.com>
ssb   nistp256/BBBBBBBBBBBBBBBB YYYY-MM-DD [E]
      Key fingerprint = <subkey-fingerprint>
```

Use the full primary fingerprint below `sec`, without spaces, when configuring
Git or exporting the public key.

### Back up, import or remove a GPG key

Make a portable backup if your key-transfer process requires one. Set
`KEY_FINGERPRINT` to the full primary fingerprint from the listing above. The
second export contains your **private key**, not just its public half.
`umask 077` creates that file readable only by you, and `chmod 600` also fixes a
file left by an earlier export:

```shell
KEY_FINGERPRINT=YOUR_KEY_FINGERPRINT
gpg --list-secret-keys --keyid-format LONG "$KEY_FINGERPRINT"
gpg --armor --export "$KEY_FINGERPRINT" > "$HOME/.gnupg/github-signing-key.pub.asc"
(umask 077 && gpg --armor --export-secret-keys "$KEY_FINGERPRINT" > "$HOME/.gnupg/github-signing-key.private.asc")
chmod 600 "$HOME/.gnupg/github-signing-key.private.asc"
```

Transfer the private backup through your organisation's approved secure process.
Keep it outside the repository and remove any temporary copy once the backup is
verified. To restore it on another machine, import the private backup from its
secure location and confirm that the secret key appears:

```shell
gpg --import /path/to/secure-backup.asc
gpg --list-secret-keys --keyid-format LONG
```

If you need to remove a key locally, first confirm the fingerprint and that you
have a usable backup. These commands delete the private key, then its public key
from your local GnuPG keyring. They do not remove keys from your GitHub account:

```shell
KEY_FINGERPRINT=YOUR_KEY_FINGERPRINT
gpg --delete-secret-keys "$KEY_FINGERPRINT"
gpg --delete-keys "$KEY_FINGERPRINT"
```

### Configure Git for GPG

Replace `YOUR_KEY_FINGERPRINT` below with the full primary fingerprint. Git uses
that key for future commits. For an existing key with a different email
identity, see GitHub's
[email association guidance](https://docs.github.com/en/authentication/managing-commit-signature-verification/associating-an-email-with-your-gpg-key).

```shell
git config --global gpg.format openpgp
git config --global user.signingkey YOUR_KEY_FINGERPRINT
git config --global commit.gpgsign true
```

### Add the GPG key to GitHub

Export the **public** key to your terminal for the GitHub website. Never upload
the private-key backup:

```shell
gpg --armor --export YOUR_KEY_FINGERPRINT
```

1. Open your GitHub profile menu and select **Settings**.
2. In the **Access** section, open **SSH and GPG keys**.
3. Select **New GPG key** and enter a descriptive title.
4. Paste the complete public key from the command above into **Key**.
5. Select **Add GPG key** and confirm your account access if prompted.

Alternatively, use GitHub CLI after signing in with `gh auth login`. The default
`gh` login scopes do not include `write:gpg_key`, so add it first. The CLI reads
a public-key file, so export one if you have not already done so:

```shell
gh auth refresh -h github.com -s write:gpg_key
gpg --armor --export YOUR_KEY_FINGERPRINT > "$HOME/.gnupg/github-signing-key.pub.asc"
gh gpg-key add "$HOME/.gnupg/github-signing-key.pub.asc" --title "My signing key"
```

See GitHub's
[GPG key instructions](https://docs.github.com/en/authentication/managing-commit-signature-verification/adding-a-gpg-key-to-your-github-account).

### Troubleshoot and configure GPG agent

If GPG reports `gpg failed to sign the data`, try setting `GPG_TTY` in your
current terminal:

```shell
export GPG_TTY="$(tty)"
```

If it helps, add that export to the shell startup file you actually use so it is
set for each new terminal. On macOS, if GnuPG needs a graphical passphrase
prompt, find an installed pinentry program with `command -v pinentry-mac` and
set `pinentry-program` to its full path in `$HOME/.gnupg/gpg-agent.conf`.

If your policy allows caching, to cache the GPG signing passphrase for up to
three hours, set these options in `$HOME/.gnupg/gpg-agent.conf`. Edit existing
entries instead of adding duplicates. A longer cache increases the time an
unlocked key is available:

```text
default-cache-ttl 10800
max-cache-ttl 10800
```

Stop the agent after changing the file. GnuPG restarts it on the next use:

```shell
gpgconf --kill gpg-agent
```

## Sign with SSH 🔐

### Generate or select an SSH key

Use an existing SSH key or generate a dedicated signing key. If you create one,
use an unused path and enter its passphrase interactively. If you already have a
key, use its path in the commands below instead:

```shell
mkdir -p "$HOME/.ssh"
chmod 700 "$HOME/.ssh"
ssh-keygen -t ed25519 -C "your.name@example.com" \
  -f "$HOME/.ssh/github-signing-key"
```

### Configure Git for SSH

Tell Git to sign future commits with that private key:

```shell
git config --global gpg.format ssh
git config --global user.signingkey "$HOME/.ssh/github-signing-key"
git config --global commit.gpgsign true
```

### Add the SSH signing key to GitHub

Display only the public key. If you are using an existing SSH key, substitute
its public-key path:

```shell
cat "$HOME/.ssh/github-signing-key.pub"
```

1. Open your GitHub profile menu and select **Settings**.
2. In the **Access** section, open **SSH and GPG keys**.
3. Select **New SSH key** and enter a descriptive title.
4. Set **Key type** to **Signing Key**.
5. Paste the public key from the command above into **Key**.
6. Select **Add SSH key** and confirm your account access if prompted.

If this key is already registered as an authentication key, add it again as a
signing key. Alternatively, use GitHub CLI after signing in with
`gh auth login`. Add the `write:ssh_signing_key` scope first, then use the
public-key path you chose:

```shell
gh auth refresh -h github.com -s write:ssh_signing_key
gh ssh-key add "$HOME/.ssh/github-signing-key.pub" --type signing --title "My signing key"
```

See GitHub's
[SSH key instructions](https://docs.github.com/en/authentication/connecting-to-github-with-ssh/adding-a-new-ssh-key-to-your-github-account).
If Git cannot prompt for your key's passphrase, follow GitHub's
[ssh-agent setup](https://docs.github.com/en/authentication/connecting-to-github-with-ssh/generating-a-new-ssh-key-and-adding-it-to-the-ssh-agent)
to load the key securely.

## Verify signing ✅

After your next normal commit and push, check that GitHub shows **Verified**
beside the commit. This confirms that GitHub recognised the signature and its
associated public key, not that the template configured signing for you. If a
GPG signature is **Unverified**, check that the uploaded public key, the key's
email identity and `git config user.email` agree with your verified GitHub
email. For other failures, see GitHub's
[signature troubleshooting](https://docs.github.com/en/authentication/troubleshooting-commit-signature-verification/checking-your-commit-and-tag-signature-verification-status).

## Signed commits on main 🔏

The template recommends requiring signed commits on `main`. For the ruleset
configuration, see [Publish releases](Publish_releases.md#rulesets).

Two kinds of commit reach `main`:

- **Squash merges.** GitHub signs the squash commit it creates when you merge a
  pull request in the web interface. That does not exempt your branch commits.
  GitHub checks a test merge that includes the head branch commits, so unsigned
  branch commits can block the merge. Sign every commit on your branch. If an
  unsigned commit blocks a merge, rewrite it with a signature and force push the
  branch. Do not add a bypass to the signed commits ruleset. See GitHub's
  [require signed commits](https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/managing-rulesets/available-rules-for-rulesets#require-signed-commits)
  rule. Pull requests from bots are checked the same way. If a bot cannot sign
  its commits, escalate to a maintainer.
- **Release commits.** See
  [Publish releases](Publish_releases.md#signing-key-of-the-release-bot) for the
  release bot's signing key and its rotation.
