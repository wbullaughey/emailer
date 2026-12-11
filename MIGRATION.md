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

## 3. Copy the secrets (not in git, copy by hand)

These are gitignored. Move them with scp/AirDrop/USB — never commit them.

Into the project directory:
- `service-account.json`

Into `~/.emailer/` (create it; each file mode 600):
- `gmail_app_password`
- `twilio_auth_token`
- `twilio_sid`
- `twilio_from`

```
mkdir -p ~/.emailer && chmod 700 ~/.emailer
chmod 600 ~/.emailer/gmail_app_password ~/.emailer/twilio_auth_token \
          ~/.emailer/twilio_sid ~/.emailer/twilio_from
```

Alternatively, instead of the `~/.emailer` files, store the Gmail and Twilio
secrets in the login Keychain (see `run-emailer.sh` for the
`security add-generic-password` commands). The `~/.emailer` files exist for
when the daemon runs before anyone logs in and the Keychain is locked.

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
and you should get the start-up notice email.
