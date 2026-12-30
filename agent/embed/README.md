# Agent in an iframe

Talk to a [SpatialReal Agent](https://docs.spatialreal.ai/agent/introduction) on a page of your own. The only code is one `<iframe>`.

Docs: [Quickstart](https://docs.spatialreal.ai/overview/quickstart)

## You need

- A [SpatialReal Studio](https://app.spatialreal.ai) account
- A browser with a microphone

## Run it

1. In Studio, create an agent — describe it in a sentence and let Studio build it.
2. On the agent, add a **Website embed** link and set it to **Published**.
3. Copy the link's ID into `index.html`, in place of `YOUR_LINK_ID`.
4. Open `index.html` in your browser, click **Start**, allow the microphone and speak.

Keep `allow="microphone; autoplay"` on the iframe: without it the agent can't hear you.

The agent can also show cards, such as pictures, choices and forms. Turn on the content window in the agent's settings in Studio; the embedded page and the floating widget then show them on their own, with no change to the `<iframe>`. See [Content window](https://docs.spatialreal.ai/agent/design/content-window).

Before you put the page online, add its address to the link's **Allowed sites** in Studio.
