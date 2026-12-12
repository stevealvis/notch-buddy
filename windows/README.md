# Notch Buddy for Windows 🕷️

The same companion as the Mac app, rebuilt for Windows 10/11 with Electron.
Buddy is a chibi Spider-Man hanging on a web thread from the top-centre of the screen, doing stunts (swings, bungee drops, flips, twirls, web-shots, hanging upside-down and slowly lowering himself).
The AI is still **free and 100% local** (Ollama).

## Install (on the Windows PC)
1. Install **Node.js LTS** from nodejs.org.
2. Install **Ollama** from ollama.com. On first run Buddy downloads `llama3.2:3b` and `qwen2.5:3b` (about 4 GB).
3. Copy this `windows` folder to the PC (leave out `node_modules`), open a terminal in it and run:
   ```
   npm install
   npm start
   ```
4. To get a real installer instead: `npm run dist` → `dist\Notch Buddy Setup 1.0.0.exe` (plus a portable `.exe`).

## Use it
| Action | How |
|---|---|
| Open chat & actions | Click Spider-Man, press **Alt+Space**, or click the tray icon |
| Close chat | Esc, or click anywhere else (📌 keeps it open) |
| Turn on/off | Tray icon → *Notch Buddy*, or the switch in the chat |
| Voice replies | 🔈 in the chat, or tray → *Speak Replies* |
| Quick actions | Right-click Spider-Man |
| Pet / Poke / Shake | Rub the cursor over it · click its face in the chat · shake the mouse |
| Scroll down on him | Opens chat; sideways scroll on a touchpad = next/previous track |
| Hand gestures | ✋ in the chat, tray → *Hand Gestures (Camera)*, or right-click Spider-Man |

If Alt+Space is already taken (for example by PowerToys Run), Buddy uses **Ctrl+Alt+Space**. The tray menu shows the key it got.

## Hand gestures (camera)
Turn them on and hold a pose up to your webcam for about a second:

| Gesture | Does |
|---|---|
| 👋 Wave (open palm, side to side) | Buddy says hi |
| ✋ Open palm, held still | Play / pause |
| ✌️ Peace sign | Next track |
| ☝️ Point up | Opens the chat |
| ✊ Fist | Closes the chat |
| 👍 Thumbs up | Buddy cheers |

Recognition runs entirely on your PC (MediaPipe, about 9 frames a second), and nothing is recorded or sent anywhere. The camera is only on while gestures are turned on.
If Buddy says the camera is blocked, turn on **Settings → Privacy & security → Camera → Let desktop apps access your camera**.

## Hindi voice
Buddy uses the voices installed in Windows. To hear Hindi, add one: **Settings → Time & language → Speech → Add voices → Hindi** (Kalpana / Hemant). Then pick it under tray → **Voice**.

## Differences from the Mac version
- Shell commands run in **PowerShell**, and only after you click **Allow**.
