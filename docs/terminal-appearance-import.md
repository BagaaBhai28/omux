# Terminal Appearance Import Walkthrough

Omux can import terminal colors and font settings from Apple Terminal, Ghostty, and iTerm2 via **Settings → Terminal → Import Profile**.

## Supported Formats & Preparation

### 1. Apple Terminal (`.terminal`)
1. Open **Terminal** on macOS and go to **Settings → Profiles**.
2. Select the profile you want to export.
3. Click the **More** (`...`) button at the bottom of the profile list and choose **Export...**.
4. Save the `.terminal` file.

### 2. Ghostty (`config`)
Ghostty uses a plain-text configuration file (typically `~/.config/ghostty/config`). You can import your existing Ghostty config or create a minimal file with visible color overrides, for example:

```ini
background = 1e1e2e
foreground = cdd6f4
cursor-color = f5e0dc
selection-background = 585b70
font-family = Menlo
font-size = 14
```

### 3. iTerm2 (`.itermcolors`)
1. Open **iTerm2** and go to **Settings → Profiles → Colors**.
2. Open the **Color Presets...** dropdown in the bottom-right corner.
3. Choose **Export...** and save the `.itermcolors` file.

## Importing into Omux

1. Open Omux and go to **Settings → Terminal**.
2. Click **Import Profile** and select your `.terminal`, Ghostty `config`, or `.itermcolors` file.

### What Omux Imports
- **Colors:** Supported ANSI palette colors, terminal text (foreground), background, cursor, and selection colors.
- **Fonts:** Available fixed-width (monospace) fonts and font sizes when specified by the profile.

## Verifying and Resetting

- **Verify:** Open a new terminal tab or inspect an active terminal in Omux to confirm the updated background, text, cursor, and selection colors are applied.
- **Return to Default:** Open **Settings → Terminal** and use the reset/default control to restore Omux's built-in appearance.
