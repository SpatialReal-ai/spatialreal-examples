# Agent in an Android app

A Jetpack Compose app with your own interface for a SpatialReal Agent: the Android SDK runs the conversation and shows the agent's avatar, with captions for both sides. The agent can show cards while it talks, and the app can tell the agent what happens in it.

Docs: [Your own app](https://docs.spatialreal.ai/agent/reach/your-own-app) (Android tab)

## Before you start

- Android Studio
- An Android phone or tablet on Android 7.0 (API 24) or later, with a 64-bit ARM processor and Vulkan support
- An agent created in [SpatialReal Studio](https://app.spatialreal.ai), and its **Agent ID**
- The **App ID** of the app the agent runs under ([Apps & API keys](https://docs.spatialreal.ai/studio/api-keys)), and a **temporary session token** ([Session tokens](https://docs.spatialreal.ai/overview/session-tokens#temporary-tokens-for-testing))

## Configure

Open this folder in Android Studio. Gradle fetches the SpatialReal SDK (`ai.spatialreal:android`) on its own.

Fill in `app/src/main/java/ai/spatialreal/examples/agent/Config.kt`:

| Value | What it is |
| --- | --- |
| `APP_ID` | Your App ID |
| `AGENT_ID` | The agent to talk to |
| `SESSION_TOKEN` | A temporary token from Studio. A real app fetches one from its own server, as in [Issue session tokens](https://docs.spatialreal.ai/agent/reach/your-own-app#issue-session-tokens) |

## Run

Connect your device, choose it in Android Studio, and press **Run**. From a terminal:

```bash
./gradlew installDebug
```

## What you should see

1. The agent's avatar appears, standing still, in front of the background its owner set in Studio (if any). Nothing is billed yet.
2. Tap **Start** and allow the microphone. The session goes `live`, and billing starts.
3. Say something. The agent answers in its voice, lips in sync, and the captions show both sides of the conversation.
4. While the session is live, tap **Open pricing**, then ask "What am I looking at?": the agent knows, though it said nothing when you tapped. Tap **Payment fails**, and it brings that up itself.
5. With [cards](#cards) turned on for the agent, ask for something to look at, such as "Give me a quiz question". While a card is up it takes the place of the captions and the two buttons, and what you tap goes back to the agent.
6. Tap **End** to finish. **Start** opens a new conversation.

If the agent, a time limit or your credits end the conversation, the app says so and why. It doesn't reconnect on its own.

## How it works

```mermaid
sequenceDiagram
    participant App as Your app<br/>(ChatController.kt)
    participant SR as SpatialReal

    Note over App,SR: The app opens
    App->>SR: createSession(), with the App ID, the agent ID and the session token from Config
    SR-->>App: The agent's avatar
    Note over App: The avatar stands still. Nothing is billed.

    Note over App,SR: Tap Start
    Note over App: The app asks for the microphone first
    App->>SR: start(): connect, and open the microphone
    Note over App: Live. Billing starts.

    loop Every turn
        App->>SR: Your voice
        SR-->>App: The agent's reply, in its voice, with motion
        SR-->>App: Captions for both sides
    end

    Note over App,SR: Tap End
    App->>SR: end()
    Note over App: Start opens a new conversation
```

SpatialReal runs the whole conversation: it hears you, writes the reply and speaks it as the agent. The app sends your voice and plays what comes back. A real app fetches the session token from its own server instead of `Config.kt`.

## Cards

An agent can show text, pictures, links, lists, steps, questions, countdowns, forms and maps while it talks. This app is ready for them; the agent only sends cards after you turn on **Show cards during the conversation** for it in Studio, under [**Content window**](https://docs.spatialreal.ai/agent/design/content-window). If your Studio doesn't have that setting yet, everything else in this example works the same, without cards.

- `ChatController.create()` passes `content = true` and registers `onContent` before `start()`.
- `Cards.kt` draws the cards and sends back what the user does with `sendContentAction()`. Restyle it as you like, but keep drawing every kind of block, and don't log what is on a card or in a form.

## Tell the agent what happens in your app

`ChatController.tellAgent()` calls `sendContext()`. The two buttons stand in for real events in your app:

```kotlin
chat.sendContext("The user opened the pricing page, Team plan selected")       // the agent takes note, silently
chat.sendContext("The payment failed: the card was declined", respond = true)  // it also says something about it
```

## How it maps to the docs

| Docs step (Android tab) | Where it is |
| --- | --- |
| Install the SDK | `gradle/libs.versions.toml`, `app/build.gradle.kts`, and `INTERNET` / `RECORD_AUDIO` in `AndroidManifest.xml` |
| Add the screen | `ChatScreen` in `MainActivity.kt` |
| Start a conversation | `ChatController.create()`, and `start()` after the microphone prompt |
| Captions | `ChatController.show()`, rendered by `ChatScreen` |
| Cards | `ChatController.create()` and `Cards.kt` |
| Tell the agent what happens | `ChatController.tellAgent()` |
| When a session ends | `ChatController.report()` |
| Clean up | `ChatController.release()`, from `MainActivity.onDestroy()` |

## Something doesn't work?

- **`credential-invalid` when the app opens**: the App ID, token and Agent ID must belong to the same app.
- **`credential-expired`**: the temporary token has run out. Create a new one in Studio.
- **No cards appear**: turn cards on for this agent, as in [Cards](#cards), then start a new conversation.
- **`not-supported` or `not-allowed` when you tap Open pricing or Payment fails**: this session can't take context from the app. The conversation goes on without it; tapping again won't help.
- **The app says it needs the microphone**: allow it under the app's permissions in **Settings**, then tap **Start** again.

Every error code is listed in [Error codes](https://docs.spatialreal.ai/agent/error-codes).
