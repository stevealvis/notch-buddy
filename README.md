# Notch Buddy 🕷️

A little chibi Spider-Man who hangs on a web thread from the notch at the top of your Mac's screen. Click him to chat and get things done. He sways on his web and every so often does a stunt: swings, bungee drops, flips, twirls, zips up into the notch and back, shoots a web, or flips upside-down and slowly lowers himself on the web. The spider on his chest glows green when the AI is ready, orange while loading and purple while thinking.

**Windows too:** see [windows/README.md](windows/README.md).

Its eyes follow your cursor, it blinks, falls asleep when you're idle, and it can answer questions and do things on your Mac.
The AI is **free and 100% local** (Ollama + Qwen 2.5 3B running on your M1), so there are no API keys and nothing leaves your laptop.

## Use it
| Action | How |
|---|---|
| Open chat & actions | Click Spider-Man, or press **⌥ Space** |
| Close chat | Esc, or click anywhere else |
| **Turn everything on/off** | The switch in the menu-bar 🙂 icon, or the **Power** switch in the chat |
| Voice replies | 🔈 button in the chat, or the menu |
| Change AI model | Menu bar → AI Model |

Turning it **off** hides the companion, disables the hotkey, cancels reminders and unloads the AI model from RAM.

## Voice & Hindi 🇮🇳
Buddy is a girl who speaks **Hindi and English** in the voice of **Lekha** (macOS's Hindi voice).
- Write in English and she replies in English. Write in Hindi or Hinglish ("mujhe ek joke sunao", "Safari khol do") and she replies in Hindi (Devanagari), using feminine forms (मैं कर सकती हूँ).
- Menu bar → **Voice** to pick a voice, test it, or download a better **Enhanced/Premium** version (System Settings → Accessibility → Spoken Content → System Voice → Manage Voices → Hindi).
- She uses two free local models: **Llama 3.2 3B** for talking (good Hindi) and **Qwen 2.5 3B** for doing things on the Mac (reliable tool use). You can change both under Menu bar → **AI Brain**.

## Gestures
**On Spider-Man (trackpad / mouse)**
| Gesture | What happens |
|---|---|
| Two-finger swipe down on him | Opens chat |
| Two-finger swipe up on the chat header | Closes chat |
| Two-finger swipe left / right on him | Previous / next track |
| Pull him down | The web stretches; pull far enough to open chat, let go early and he bounces back |
| Rub the cursor back and forth over it | Petting 🥰 (heart eyes) |
| Right-click | Quick actions: play/pause, battery, dark mode, screenshot, toggles, turn off |

**Personality**
| Gesture | What happens |
|---|---|
| Shake the mouse fast | Gets dizzy 😵‍💫, or wakes up if asleep |
| Click its face in the chat repeatedly | Poke: surprised → giggles → annoyed 😤 → ignores you |

**Hand gestures (camera, off by default)**
Turn them on with the ✋ button in the chat, the right-click menu or the menu bar. Everything is processed on-device and nothing is saved.
| Hand | Action |
|---|---|
| 👋 Wave | Says hi |
| ✋ Open palm (hold) | Play / pause music |
| ☝️ Point up (hold) | Opens chat |
| ✌️ Peace (hold) | Next track |
| 👍 Thumbs up | Happy reaction |
| ✊ Fist (hold) | Closes chat |

## Things you can say
- "How's my battery?" · "What's the weather in Delhi?"
- "Open Spotify" · "Quit Safari" · "Open my Downloads folder"
- "Set volume to 30" · "Switch to dark mode" · "Next song"
- "Find my resume PDF" · "Take a screenshot"
- "Remind me in 20 minutes to drink water"
- "Save a note called Ideas: build a robot"  → `~/Documents/Notch Buddy Notes/`
- "How much disk space does my Downloads folder use?"  → runs a terminal command **only after you click Allow**
- Or just ask anything: "Explain black holes simply"

Buddy also pops out on its own to greet you and to warn you when the battery is low.

## Build / install
```sh
./build.sh            # builds build/Notch Buddy.app
./build.sh install    # copies it to /Applications and launches it (needed for "Launch at Login")
```
Requires `brew install ollama`. The app starts the Ollama server itself, and on first run it downloads the model if it's missing.

The first time Buddy controls dark mode or music, or takes a screenshot, macOS will ask for permission. Click Allow.
