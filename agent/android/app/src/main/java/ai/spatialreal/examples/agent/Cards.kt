package ai.spatialreal.examples.agent

import ai.spatialreal.android.facade.chat.ContentAction
import ai.spatialreal.android.facade.chat.ContentActionResult
import ai.spatialreal.android.facade.chat.ContentBlock
import ai.spatialreal.android.facade.chat.ContentCard
import ai.spatialreal.android.facade.chat.ContentField
import ai.spatialreal.android.facade.chat.ContentSpan
import android.os.SystemClock
import androidx.compose.foundation.ScrollState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.changedToDown
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.LinkAnnotation
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.withLink
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import coil3.compose.AsyncImage
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/** After the cards change, taps are ignored this long: they were meant for what was there before. */
private const val SETTLE_MS = 400L

/**
 * Draws the agent's cards. Draw every kind of block: the agent assumes the user sees them.
 * Card text and form values can be personal data, so never log them.
 * [scope] must outlive the panel: closing the last card takes the panel away.
 */
@Composable
fun CardPanel(controller: ChatController, scope: CoroutineScope, modifier: Modifier = Modifier) {
    val cards = controller.cards
    val ids = cards.map { it.id }
    val changedAt = remember(ids) { SystemClock.elapsedRealtime() }

    // A countdown can time the question beside it: it stays in view, above the part that scrolls
    val (clocks, others) = cards.partition { it.blocks.singleOrNull() is ContentBlock.Countdown }

    Column(
        modifier.pointerInput(changedAt) {
            awaitPointerEventScope {
                while (true) {
                    val event = awaitPointerEvent(PointerEventPass.Initial)
                    if (SystemClock.elapsedRealtime() - changedAt < SETTLE_MS) {
                        event.changes.forEach { if (it.changedToDown()) it.consume() }
                    }
                }
            }
        },
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        val act: (ContentCard, ContentAction, (ContentActionResult) -> Unit) -> Unit = { card, action, onResult ->
            scope.launch { controller.act(card, action)?.let(onResult) }
        }
        for (card in clocks) key(card.id) {
            // One line, to leave room for the card below
            Card(Modifier.fillMaxWidth()) {
                Row(Modifier.padding(start = 12.dp), verticalAlignment = Alignment.CenterVertically) {
                    Column(Modifier.weight(1f)) { CountdownBlock(card.blocks.single() as ContentBlock.Countdown, card.title) }
                    TextButton(onClick = { act(card, ContentAction.close()) {} }) { Text("Close") }
                }
            }
        }
        // A new card starts at its top, not where the last one was scrolled to
        val scroll = remember(others.firstOrNull()?.id) { ScrollState(0) }
        Column(
            Modifier.weight(1f, fill = false).verticalScroll(scroll),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            for (card in others) key(card.id) { CardView(card, controller, act) }
        }
    }
}

@Composable
private fun CardView(
    card: ContentCard,
    controller: ChatController,
    act: (ContentCard, ContentAction, (ContentActionResult) -> Unit) -> Unit,
) {
    var sending by remember { mutableStateOf(false) }
    var problem by remember { mutableStateOf<Pair<ContentCard, String>?>(null) } // and the version of the card it is about
    val values = remember { mutableStateMapOf<String, String>() } // field id -> what the user typed
    val errors = remember { mutableStateMapOf<String, String>() } // field id -> what is wrong with it

    val send: (ContentAction) -> Unit = { action ->
        sending = true
        problem = null
        errors.clear()
        act(card, action) { result ->
            sending = false
            errors.putAll(result.fieldErrors)
            val text = when (result.reason) {
                // Accepted, or the card is already answered or gone: the card itself shows it
                null, ContentActionResult.NOT_OPEN, ContentActionResult.CLOSED, ContentActionResult.NOT_LIVE -> null
                ContentActionResult.INVALID -> "Please check your answer."
                // Sending the same action again is safe: it counts once
                else -> "That did not go through. Please try again."
            }
            problem = text?.let { card to it }
        }
    }

    // Links open in the browser. The agent then waits instead of asking if the user is still there.
    val uriHandler = LocalUriHandler.current
    val open: (String) -> Unit = { url ->
        if (runCatching { uriHandler.openUri(url) }.isSuccess) controller.noteActivity(card)
    }

    Card(Modifier.fillMaxWidth()) {
        Column(Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(card.title.orEmpty(), Modifier.weight(1f), style = MaterialTheme.typography.titleMedium)
                TextButton(onClick = { act(card, ContentAction.close()) {} }) { Text("Close") }
            }
            for (block in card.blocks) key(block.id) {
                when (block) {
                    is ContentBlock.Text -> TextBlock(block, open)
                    is ContentBlock.Image -> {
                        val (width, height) = block.width to block.height
                        val ratio = if (width == null || height == null) 4f / 3 else width.toFloat() / height
                        AsyncImage(block.url, block.alt, Modifier.fillMaxWidth().aspectRatio(ratio.coerceIn(0.5f, 4f)))
                        block.caption?.let { Text(it, style = MaterialTheme.typography.bodySmall) }
                    }
                    is ContentBlock.Link -> LinkButton(block.label, block.host) { open(block.url) }
                    is ContentBlock.ItemList -> ListBlock(block, enabled = !sending, send, open)
                    is ContentBlock.Steps -> block.items.forEachIndexed { i, step ->
                        Text("${i + 1}. ${step.title}", fontWeight = if (i == block.current) FontWeight.Bold else null)
                        step.detail?.let { Text(it, style = MaterialTheme.typography.bodySmall) }
                    }
                    is ContentBlock.Choices -> ChoicesBlock(block, enabled = !sending, send)
                    is ContentBlock.Countdown -> CountdownBlock(block)
                    is ContentBlock.Form -> FormBlock(block, enabled = !sending, values, errors, send) {
                        controller.noteActivity(card) // typing: the agent waits
                    }
                    is ContentBlock.Map -> {
                        // Show the map picture whole: the map's credits are printed in its corners
                        block.image?.let { AsyncImage(it, "Map of ${block.place}", Modifier.fillMaxWidth().aspectRatio(2f)) }
                        Text(block.place, fontWeight = FontWeight.Bold)
                        Text(block.address)
                        block.directionsUrl?.let { url -> LinkButton("Directions", block.host.orEmpty()) { open(url) } }
                    }
                    else -> {} // a kind this SDK version doesn't know
                }
            }
            // Once the card has been updated, the card itself shows what happened
            problem?.let { (about, text) -> if (about === card) Text(text, color = MaterialTheme.colorScheme.error) }
        }
    }
}

/** Always show where a link goes. */
@Composable
private fun LinkButton(label: String, host: String, onClick: () -> Unit) {
    OutlinedButton(onClick) { Text(label) }
    Text(host, style = MaterialTheme.typography.bodySmall)
}

@Composable
private fun TextBlock(block: ContentBlock.Text, open: (String) -> Unit) {
    block.heading?.let { Text(it, style = MaterialTheme.typography.titleSmall) }
    for (paragraph in block.body) {
        for (spans in paragraph.items) {
            Row {
                if (paragraph.isBullets) Text("•  ")
                Text(styled(spans, open))
            }
        }
    }
}

private fun styled(spans: List<ContentSpan>, open: (String) -> Unit): AnnotatedString = buildAnnotatedString {
    for (span in spans) withStyle(SpanStyle(fontWeight = if (span.bold) FontWeight.Bold else null)) {
        val url = span.href
        if (url == null) {
            append(span.text)
        } else {
            withLink(LinkAnnotation.Clickable(url) { open(url) }) {
                withStyle(SpanStyle(textDecoration = TextDecoration.Underline)) { append(span.text) }
            }
            append(" (${span.host})")
        }
    }
}

@Composable
private fun ListBlock(block: ContentBlock.ItemList, enabled: Boolean, send: (ContentAction) -> Unit, open: (String) -> Unit) {
    for (row in block.rows) key(row.id) {
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
            row.thumbnail?.let { AsyncImage(it, null, Modifier.size(48.dp)) }
            Column(Modifier.weight(1f)) {
                Text(row.title + if (row.id == block.picked) " (selected)" else "", fontWeight = FontWeight.Medium)
                row.subtitle?.let { Text(it, style = MaterialTheme.typography.bodySmall) }
                row.value?.let { Text(it) }
            }
        }
        row.button?.let { button ->
            val url = button.url
            if (url != null) {
                LinkButton(button.label, button.host.orEmpty()) { open(url) }
            } else {
                OutlinedButton({ send(ContentAction.pick(block.id, row.id)) }, enabled = enabled && block.isOpen) { Text(button.label) }
            }
        }
    }
}

@Composable
private fun ChoicesBlock(block: ContentBlock.Choices, enabled: Boolean, send: (ContentAction) -> Unit) {
    block.prompt?.let { Text(it, fontWeight = FontWeight.Medium) }
    for (option in block.options) {
        val result = when (option.id) {
            block.correct -> if (option.id == block.selected) " — your answer, correct" else " — correct answer"
            block.selected -> " — your answer"
            else -> ""
        }
        OutlinedButton(
            onClick = { send(ContentAction.choose(block.id, option.id)) },
            modifier = Modifier.fillMaxWidth(),
            enabled = enabled && block.isOpen,
        ) { Text(option.label + result) }
    }
    block.score?.let { Text("Score: ${it.right} of ${it.of}") }
    if (block.state == "expired") Text("No longer open")
}

@Composable
private fun CountdownBlock(block: ContentBlock.Countdown, title: String? = null) {
    var left by remember(block) { mutableLongStateOf(block.remainingMillis()) }
    LaunchedEffect(block) {
        while (block.isRunning && left > 0) {
            delay(250)
            left = block.remainingMillis()
        }
    }
    val seconds = (left + 999) / 1000
    val time = when (block.state) {
        "running" -> "%d:%02d".format(seconds / 60, seconds % 60)
        "cancelled" -> "Cancelled"
        else -> "Time is up"
    }
    Text(listOfNotNull(block.label ?: title, time).joinToString("  "), style = MaterialTheme.typography.titleLarge)
}

@Composable
private fun FormBlock(
    block: ContentBlock.Form,
    enabled: Boolean,
    values: MutableMap<String, String>,
    errors: MutableMap<String, String>,
    send: (ContentAction) -> Unit,
    onTyping: () -> Unit,
) {
    if (block.state == "submitted") {
        Text("Sent. Thank you.")
        return
    }
    val open = enabled && block.isOpen
    for (field in block.fields) key(field.id) {
        FieldView(field, values[field.id].orEmpty(), errors[field.id], open) {
            values[field.id] = it
            errors.remove(field.id)
            onTyping()
        }
    }
    Button({ send(ContentAction.submit(block.id, values.filterValues { it.isNotEmpty() })) }, enabled = open) {
        Text(block.submit.ifEmpty { "Send" })
    }
    if (block.state == "expired") Text("No longer open")
}

@Composable
private fun FieldView(field: ContentField, value: String, error: String?, enabled: Boolean, onChange: (String) -> Unit) {
    OutlinedTextField(
        value = value,
        // maxLength counts Unicode code points, not Kotlin chars
        onValueChange = { if (it.codePointCount(0, it.length) <= field.maxLength) onChange(it) },
        modifier = Modifier.fillMaxWidth(),
        enabled = enabled,
        label = { Text(field.label + if (field.required) " *" else "") },
        isError = error != null,
        supportingText = error?.let {
            {
                Text(
                    when (it) {
                        "required" -> "Please fill this in"
                        "email" -> "Check the email address"
                        "tel" -> "Check the phone number"
                        else -> "Please check this"
                    }
                )
            }
        },
        singleLine = field.type != "textarea",
        keyboardOptions = KeyboardOptions(
            keyboardType = when (field.type) {
                "email" -> KeyboardType.Email
                "tel" -> KeyboardType.Phone
                else -> KeyboardType.Text
            }
        ),
    )
}
