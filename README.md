# How to Use

## 1. Set Up Telegram Secrets (One-Time)
Go to your GitHub repository → **Settings** → **Secrets and variables** → **Actions** → **New repository secret**:

| Secret Name | Description |
|---|---|
| `TG_TOKEN` | Telegram Bot Token from [@BotFather](https://t.me/BotFather) |
| `TG_CHAT_ID` | Target Chat ID / Channel ID / Group ID |

> If you don't want to use Telegram notifications, disable **Send notifications & flashable zip to Telegram** when running the workflow.

## 2. Run a Build
1. Open the **Actions** tab → select **Build Kernel** → click **Run workflow**.
2. Select your **device** from the dropdown, then enter the kernel **repo** and **branch** (for `gki-manifest` devices like `topaz`, `repo` is optional as a default is already set in the config).
3. Configure any optional flags (`status`, `enable_ksu`, `use_ccache`, `sign_zip`, `send_telegram`, `upload_artifact`).
4. Click **Run workflow**.

## 3. Add a New Device
1. Create a new config file at `devices/<codename>.conf` (use `devices/sweet.conf` or `devices/topaz.conf` as a template).
2. Add `<codename>` to the `device` input `options:` list in `.github/workflows/build_kernel.yml`.
3. Commit and push your changes.
