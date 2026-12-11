# Moving the emailer to another Mac

Steps to run the emailer on a new machine (e.g. the laptop). The git repo
carries the code; the binary, secrets, and some templates are **not** in git
and must be copied by hand. Only one machine may run the emailer at a time, or
every message is sent twice.

## 0. Stop it on the old Mac first

On the machine that is currently running it:

```
sudo launchctl bootout system/local.emailer   # unload the boot daemon
pgrep -fl bin/emailer                          # must print nothing
```

If a launch *agent* was used instead of the daemon:
`launchctl bootout gui/$(id -u)/local.emailer`. Do not start on the new
machine until `pgrep` here is empty.

## 1. Get the code

```
git clone https://github.com/wbullaughey/emailer.git single-emailer
cd single-emailer
```

(Or `git pull` if it is already cloned.)

## 2. Build the binary (not in git)

This is an Ada/Alire crate. Install Alire (`alr`) and a GNAT toolchain first,
then:

```
./build.sh          # runs `alr build`, writes bin/emailer and bin/test_emailer
./test_emailer      # offline tests, optional sanity check
```

`build.sh` also generates `src/build_info.ads/.adb` (gitignored), so always
build with `./build.sh`, not `alr build` alone. Requires `curl` and `openssl`
on PATH (macOS has both).

## 3. Set up the secrets (regenerate them here, do not transfer them)

**Never email, message, or commit these secrets, even in a password-protected
zip.** The safest move is not to transfer the old files at all: generate fresh
secrets directly on this machine from a browser, and let the old ones be
retired. That also invalidates anything that may have leaked.

Create the directory first:

```
mkdir -p ~/.emailer && chmod 700 ~/.emailer
```

**Gmail app password** — at https://myaccount.google.com/apppasswords create a
new app password for the account, then write it here (no spaces needed):

```
printf '%s' 'NEWAPPPASSWORD' > ~/.emailer/gmail_app_password
chmod 600 ~/.emailer/gmail_app_password
```

**Twilio auth token** — in the Twilio Console, rotate/create the token (Account
> API keys & tokens), then:

```
printf '%s' 'NEWAUTHTOKEN' > ~/.emailer/twilio_auth_token
chmod 600 ~/.emailer/twilio_auth_token
```

**Twilio SID and sender** — these are identifiers, not secrets; read them off
the Twilio Console and write them in:

```
printf '%s' 'ACxxxxxxxx' > ~/.emailer/twilio_sid          # Account SID
printf '%s' 'MGxxxxxxxx' > ~/.emailer/twilio_from          # messaging service SID
chmod 600 ~/.emailer/twilio_sid ~/.emailer/twilio_from
```

**`service-account.json`** (project directory) — do not copy the old file. In
Google Cloud Console → IAM & Admin → Service Accounts → the emailer account →
Keys → Add key → create a new JSON key, download it on this machine, save it as
`service-account.json` in the project directory, then delete the old key in the
console.

Alternatively, instead of the `~/.emailer` files, store the Gmail and Twilio
secrets in the login Keychain (see `run-emailer.sh` for the
`security add-generic-password` commands). The `~/.emailer` files exist for
when the daemon runs before anyone logs in and the Keychain is locked.

If you must move an existing secret between machines rather than regenerate it,
use AirDrop or a USB drive, or an AES-256 archive (`7z a -p -mhe=on ...`, not
the default zip) with the password sent over a different channel than the file.

## 4. Copy the per-tab templates (not in git, copy by hand)

These name volunteers' phone numbers, so they are kept out of the repo:
- `camera_message.txt`, `camera_text.txt`
- `inhouse_sound_message.txt`, `inhouse_sound_text.txt`
- `streaming_sound_message.txt`, `streaming_sound_text.txt`

The `unassigned_*.txt` templates **are** in git, so they arrive with the clone.

## 5. Fix the absolute paths if needed

`local.emailer.daemon.plist` and `local.emailer.agent.plist` hardcode
`/Users/wayne/Project/git/alr/single-emailer` and `/Users/wayne`. If the new
machine's username or clone path differs, edit those strings in whichever
plist you install.

## 6. Install and start

Boot daemon (starts with nobody logged in; see README "Running at boot"):

```
sudo cp local.emailer.daemon.plist /Library/LaunchDaemons/local.emailer.plist
sudo chown root:wheel /Library/LaunchDaemons/local.emailer.plist
sudo chmod 644 /Library/LaunchDaemons/local.emailer.plist
sudo launchctl bootstrap system /Library/LaunchDaemons/local.emailer.plist
```

If FileVault is on, a daemon cannot start before login; use the launch agent
instead: `./launch_mailer.sh` (installs `local.emailer.agent.plist`).

## 7. Verify

```
pgrep -fl bin/emailer                 # one process, launched from this dir
tail -20 ~/.emailer/emailer.out       # "emailer process started", tabs checked
```

The status tab in the spreadsheet should also update within a minute or two,
and you should get the start-up notice email. When `--alert-text` and Twilio
are configured, the emailer also texts the start-up notice right after the
email, so the log shows both and the alert phone gets a message:

```
sent the startup note to <alert-email>
texted the startup note to +1<alert-phone>
```

That text is also the quickest end-to-end check that the Twilio token and
sender are working.
