package com.bennybar.mypapers.feature.documents

import android.content.ClipData
import com.bennybar.mypapers.ai.TranscribeWorker
import kotlinx.coroutines.flow.map
import com.bennybar.mypapers.ai.AskWorker
import com.bennybar.mypapers.ai.ExtractWorker
import com.bennybar.mypapers.ai.PaperTurn
import androidx.core.content.ContextCompat
import androidx.activity.result.contract.ActivityResultContracts
import androidx.activity.compose.rememberLauncherForActivityResult
import android.content.pm.PackageManager
import android.Manifest
import android.content.Intent
import androidx.compose.animation.EnterExitState
import androidx.compose.animation.ExperimentalSharedTransitionApi
import androidx.compose.animation.SharedTransitionScope
import androidx.compose.animation.core.animateDp
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.Box
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material.icons.outlined.AutoAwesome
import androidx.compose.material.icons.outlined.ContentCopy
import androidx.compose.material.icons.outlined.Edit
import androidx.compose.material.icons.outlined.Share
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ExperimentalMaterial3ExpressiveApi
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.IconButtonDefaults
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.LoadingIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.ClipEntry
import androidx.compose.ui.platform.LocalClipboard
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.LinkAnnotation
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextLinkStyles
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.withLink
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.core.content.FileProvider
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.bennybar.mypapers.app
import com.bennybar.mypapers.data.AI_FAILED
import com.bennybar.mypapers.data.AI_PENDING
import com.bennybar.mypapers.data.Document
import com.bennybar.mypapers.data.KeyDetail
import com.bennybar.mypapers.data.tableRows
import com.bennybar.mypapers.nav.LocalNavAnimatedScope
import com.bennybar.mypapers.nav.LocalSharedTransitionScope
import com.bennybar.mypapers.nav.documentContainerKey
import com.bennybar.mypapers.ui.Format
import com.bennybar.mypapers.ui.layoutStart
import kotlinx.coroutines.launch

@OptIn(ExperimentalMaterial3Api::class, ExperimentalSharedTransitionApi::class)
@Composable
fun DocumentDetailScreen(id: String, onBack: () -> Unit, onEdit: () -> Unit, onOpen: (String) -> Unit, onSettings: () -> Unit) {
    val flow = remember(id) { app.repository.observe(id) }
    val doc by flow.collectAsStateWithLifecycle(null)
    var seen by remember { mutableStateOf(false) }
    // Deleted (here or on another device) while open: leave.
    LaunchedEffect(doc) { if (doc != null) seen = true else if (seen) onBack() }

    val animatedScope = LocalNavAnimatedScope.current
    // The page's corners round off as it shrinks back into the card (28dp, the card's radius).
    val corner by animatedScope.transition.animateDp(label = "corner") {
        if (it == EnterExitState.Visible) 0.dp else 28.dp
    }
    val shape = RoundedCornerShape(corner)
    var menu by remember { mutableStateOf(false) }
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val aiSet = app.ai.config.collectAsStateWithLifecycle().value.isSet
    var askDialog by rememberSaveable { mutableStateOf(false) }
    // The label of the detail being reworked with the AI, while its dialog is up.
    var reworking by rememberSaveable { mutableStateOf<String?>(null) }
    var confirmReset by rememberSaveable { mutableStateOf(false) }
    var editingText by rememberSaveable { mutableStateOf(false) }
    // Ask AI runs in the background too; its question and answer wait in app.answers.
    val askRunning by remember(id) { AskWorker.observeRunning(context, id) }.collectAsStateWithLifecycle(false)
    val thread by remember(id) { app.answers.papers.map { it[id] } }.collectAsStateWithLifecycle(null)
    // The conversation sheet, put away (while it's still answering, or a paper is opened from it) or not.
    var askHidden by rememberSaveable { mutableStateOf(false) }
    val asking = thread?.lastOrNull()?.takeIf { askRunning && askHidden }?.question?.let { "Asking the AI: $it" }
    // A new answer brings the sheet back.
    val answered = thread?.count { it.done } ?: 0
    LaunchedEffect(answered) { if (answered > 0) askHidden = false }
    val snackbar = remember { SnackbarHostState() }

    // Extract all text runs in the background (minutes), with notifications.
    val transcribing by remember(id) { TranscribeWorker.observeRunning(context, id) }.collectAsStateWithLifecycle(false)
    // Its notifications; asked once (Android 13+), the job doesn't wait for the answer.
    val askNotifications = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) {}

    fun transcribe() {
        TranscribeWorker.start(context, id)
        if (ContextCompat.checkSelfPermission(context, Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
            askNotifications.launch(Manifest.permission.POST_NOTIFICATIONS)
        }
    }

    /** [reworks]: the label of the detail this reworks (its answer replaces that detail when saved). */
    fun ask(instruction: String, reworks: String? = null) {
        askHidden = false
        AskWorker.start(context, id, instruction, reworks)
        if (ContextCompat.checkSelfPermission(context, Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
            askNotifications.launch(Manifest.permission.POST_NOTIFICATIONS)
        }
    }

    with(LocalSharedTransitionScope.current) {
        Scaffold(
            containerColor = MaterialTheme.colorScheme.surfaceContainerHigh,
            snackbarHost = { SnackbarHost(snackbar) },
            modifier = Modifier.sharedBounds(
                rememberSharedContentState(documentContainerKey(id)),
                animatedScope,
                resizeMode = SharedTransitionScope.ResizeMode.RemeasureToBounds,
                clipInOverlayDuringTransition = OverlayClip(shape),
            ),
            topBar = {
                TopAppBar(
                    title = {},
                    navigationIcon = {
                        IconButton(shapes = IconButtonDefaults.shapes(), onClick = onBack) { Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "Back") }
                    },
                    actions = {
                        // Share, edit, Ask AI and extract text are on the floating toolbar below.
                        IconButton(shapes = IconButtonDefaults.shapes(), onClick = { menu = true }) { Icon(Icons.Filled.MoreVert, contentDescription = "More") }
                        DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
                            DropdownMenuItem(
                                text = { Text("Read with AI") },
                                enabled = aiSet && doc?.fileLocal == true && doc?.aiState != AI_PENDING,
                                onClick = {
                                    menu = false
                                    scope.launch { app.repository.requestReading(id) }
                                },
                            )
                            DropdownMenuItem(
                                text = { Text("Reset and read again") },
                                enabled = aiSet && doc?.fileLocal == true && doc?.aiState != AI_PENDING,
                                onClick = { menu = false; confirmReset = true },
                            )
                            DropdownMenuItem(
                                text = { Text("Move to trash", color = MaterialTheme.colorScheme.error) },
                                // Restorable from the trash for 30 days: no need to ask. The page closes as it goes.
                                onClick = { menu = false; scope.launch { app.repository.trash(id) } },
                            )
                        }
                    },
                    colors = TopAppBarDefaults.topAppBarColors(containerColor = MaterialTheme.colorScheme.surfaceContainerHigh),
                )
            },
        ) { padding ->
            doc?.let { d ->
                Box(Modifier.fillMaxSize()) {
                    DocumentDetails(
                        d, Modifier.padding(top = padding.calculateTopPadding()), onEdit,
                        canRead = aiSet,
                        asking = asking ?: if (transcribing) "Extracting all text… you'll get a notification when it's done" else null,
                        onStop = { if (asking != null) AskWorker.cancel(context, id) else TranscribeWorker.cancel(context, id) },
                        onStopReading = {
                            ExtractWorker.cancel(context, id)
                            scope.launch { app.repository.markUnread(id) }
                        },
                        onRead = { scope.launch { app.repository.requestReading(id) } },
                        onOpen = onOpen,
                        onKeepBoth = { scope.launch { app.repository.keepBoth(id) } },
                        onDelete = { scope.launch { app.repository.trash(id) } },
                        onEditText = { editingText = true },
                        onReworkDetail = if (aiSet && doc?.fileLocal == true && !askRunning) { label -> reworking = label } else null,
                    )
                    PaperToolbar(
                        d,

                        canExtract = aiSet && d.fileLocal && !transcribing,
                        onShare = { scope.launch { Sharing.share(context, listOf(d)) } },
                        onOpenWith = {
                            val uri = FileProvider.getUriForFile(context, "${context.packageName}.files", app.repository.files.file(d.id))
                            context.startActivity(
                                Intent.createChooser(
                                    Intent(Intent.ACTION_VIEW).setDataAndType(uri, d.mimeType).addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION),
                                    null,
                                ),
                            )
                        },
                        onExport = { scope.launch { Sharing.export(context, listOf(d)) } },
                        onEdit = onEdit,
                        // No key yet: to Settings to add one; already asking: back to the conversation.
                        onAsk = {
                            when {
                                !aiSet -> onSettings()
                                !d.fileLocal -> scope.launch { snackbar.showSnackbar("The file isn't on this phone yet") }
                                askRunning -> askHidden = false
                                else -> askDialog = true
                            }
                        },
                        onExtract = ::transcribe,
                        // Floats over the page, which scrolls on under it.
                        modifier = Modifier.align(Alignment.BottomCenter),
                    )
                }
            }
        }
    }
    if (confirmReset) {
        AlertDialog(
            onDismissRequest = { confirmReset = false },
            title = { Text("Reset this paper?") },
            text = { Text("Everything read or typed in (title, amounts, tags, details, your corrections) is cleared and the AI reads it again from scratch. Your notes stay.") },
            confirmButton = {
                TextButton(onClick = { confirmReset = false; scope.launch { app.repository.reset(id) } }) { Text("Reset") }
            },
            dismissButton = { TextButton(onClick = { confirmReset = false }) { Text("Cancel") } },
        )
    }
    if (editingText) {
        doc?.let { d ->
            TextEditorDialog(
                d.transcript,
                onSave = { text -> editingText = false; app.scope.launch { app.repository.saveTranscript(id, text) } },
                onDelete = { editingText = false; app.scope.launch { app.repository.saveTranscript(id, "") } },
                onDismiss = { editingText = false },
            )
        }
    }
    if (askDialog) AskDialog(onDismiss = { askDialog = false }, onAsk = { askDialog = false; ask(it) })
    reworking?.let { label ->
        AskDialog(
            title = "Rework “$label”",
            hint = "What should the AI do with it? The result replaces this detail when you save it.",
            placeholder = "e.g. as a table, in English, shorter",
            onDismiss = { reworking = null },
            onAsk = { reworking = null; ask("Rework the \"$label\" detail: $it", reworks = label) },
        )
    }
    thread?.takeUnless { askHidden }?.let { turns ->
        doc?.let { d ->
            fun mark(n: Int, change: (PaperTurn) -> PaperTurn) = app.answers.setPaper(id, turns.mapIndexed { i, t -> if (i == n) change(t) else t })
            AskPaperSheet(
                d, turns,
                onFollowUp = { ask(it) },
                onSave = { n ->
                    mark(n) { it.copy(saved = true) }
                    app.scope.launch { app.repository.saveDetails(id, turns[n].details.orEmpty(), replacing = turns[n].reworks) }
                },
                onApply = { n ->
                    mark(n) { it.copy(applied = true) }
                    turns[n].changes?.let { c -> app.scope.launch { app.repository.applyChanges(id, c) } }
                },
                onClose = { app.answers.setPaper(id, null) },
                onStop = { AskWorker.cancel(context, id) },
                // Swiped away while it's answering: kept, and back with the answer.
                onDismiss = { if (askRunning) askHidden = true else app.answers.setPaper(id, null) },
            )
        }
    }
}

/** "What should the AI find?": a one-off instruction for this paper. */
@Composable
private fun AskDialog(
    onDismiss: () -> Unit,
    onAsk: (String) -> Unit,
    title: String = "Ask AI",
    hint: String = "What should it find in this paper, or change on it? You choose what to save or apply.",
    placeholder: String = "e.g. extract the URL",
) {
    var text by rememberSaveable { mutableStateOf("") }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(title) },
        text = {
            Column {
                Text(
                    hint,
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                OutlinedTextField(
                    text, { text = it },
                    placeholder = { Text(placeholder) },
                    singleLine = true,
                    keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Sentences, imeAction = ImeAction.Done),
                    keyboardActions = KeyboardActions(onDone = { if (text.isNotBlank()) onAsk(text.trim()) }),
                    modifier = Modifier.fillMaxWidth().padding(top = 16.dp),
                )
            }
        },
        confirmButton = { TextButton(enabled = text.isNotBlank(), onClick = { onAsk(text.trim()) }) { Text("Ask") } },
        dismissButton = { TextButton(onClick = onDismiss) { Text("Cancel") } },
    )
}

@OptIn(ExperimentalMaterial3ExpressiveApi::class)
@Composable
private fun DocumentDetails(
    doc: Document,
    modifier: Modifier,
    onEdit: () -> Unit,
    canRead: Boolean,
    asking: String?,
    /** Stops what [asking] says is under way. */
    onStop: () -> Unit,
    onStopReading: () -> Unit,
    onRead: () -> Unit,
    onOpen: (String) -> Unit,
    onKeepBoth: () -> Unit,
    onDelete: () -> Unit,
    onEditText: () -> Unit,
    /** null: the AI isn't available. */
    onReworkDetail: ((String) -> Unit)?,
) {
    Column(
        modifier
            .fillMaxSize()
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 24.dp),
    ) {
        // A Hebrew title reads from the right, its subtitle under it.
        val titleAlign = if (isRtl(doc.title())) TextAlign.Right else TextAlign.Left
        Text(
            doc.title(),
            style = MaterialTheme.typography.headlineMedium,
            color = if (doc.title.isBlank() && doc.vendor.isBlank()) MaterialTheme.colorScheme.onSurfaceVariant else MaterialTheme.colorScheme.onSurface,
            textAlign = titleAlign,
            modifier = Modifier.fillMaxWidth(),
        )
        val subtitle = doc.subtitle()
        if (subtitle.isNotEmpty()) {
            Spacer(Modifier.padding(top = 4.dp))
            Text(subtitle, style = MaterialTheme.typography.bodyLarge, color = MaterialTheme.colorScheme.onSurfaceVariant, textAlign = titleAlign, modifier = Modifier.fillMaxWidth())
        }
        if (doc.aiState == AI_PENDING || doc.aiState == AI_FAILED) {
            Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.padding(top = 12.dp)) {
                AiStatus(doc, Modifier.weight(1f))
                if (doc.aiState == AI_FAILED && canRead) TextButton(onClick = onRead) { Text("Retry") }
                if (doc.aiState == AI_PENDING) TextButton(onClick = onStopReading) { Text("Stop") }
            }
        }
        if (asking != null) {
            Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.padding(top = 12.dp)) {
                LoadingIndicator(Modifier.size(28.dp))
                Text(
                    asking,
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.weight(1f).padding(start = 8.dp),
                )
                TextButton(onClick = onStop) { Text("Stop") }
            }
        }
        ExpiryLabel(doc, Modifier.padding(top = 12.dp))
        doc.duplicateOf?.let { otherId -> DuplicateBanner(otherId, onOpen, onKeepBoth, onDelete) }
        Spacer(Modifier.padding(top = 16.dp))
        if (doc.totalCents != null) {
            Text(Format.amount(doc.totalCents, doc.currency), style = MaterialTheme.typography.displaySmall, color = MaterialTheme.colorScheme.primary)
            doc.vatCents?.let {
                Text(
                    "VAT ${Format.amount(it, doc.currency)}",
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
        } else if (doc.aiState.isEmpty() && doc.title.isBlank() && doc.vendor.isBlank()) {
            // Nothing known about it yet: the ways to fill it in.
            Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                if (canRead && doc.fileLocal) {
                    FilledTonalButton(onClick = onRead) {
                        Icon(Icons.Outlined.AutoAwesome, contentDescription = null, modifier = Modifier.size(18.dp))
                        Spacer(Modifier.width(8.dp))
                        Text("Read with AI")
                    }
                    OutlinedButton(onClick = onEdit) { Text("Fill in by hand") }
                } else {
                    FilledTonalButton(onClick = onEdit) { Text("Fill in by hand") }
                }
            }
        }
        if (doc.tags.isNotEmpty()) {
            Spacer(Modifier.padding(top = 16.dp))
            TagRow(doc.tags)
        }
        if (doc.details.isNotEmpty()) {
            Spacer(Modifier.padding(top = 16.dp))
            val context = LocalContext.current
            val scope = rememberCoroutineScope()
            DetailsCard(doc.details, onReworkDetail) { details, pdf -> scope.launch { Sharing.details(context, doc, details, pdf) } }
        }
        if (doc.transcript.isNotBlank()) {
            Spacer(Modifier.padding(top = 16.dp))
            TextCard(doc.transcript, onEdit = onEditText)
        }
        if (doc.notes.isNotBlank()) {
            Spacer(Modifier.padding(top = 16.dp))
            Text(doc.notes, style = MaterialTheme.typography.bodyLarge)
        }
        Spacer(Modifier.padding(top = 24.dp))
        DocumentPreview(app.repository.files.file(doc.id), doc.mimeType, available = doc.fileLocal)
        // Room to scroll the end of the page up past the floating toolbar.
        Spacer(Modifier.navigationBarsPadding().padding(top = 112.dp))
    }
}

/** "Looks like a duplicate of …": open the other one, keep both, or delete this one. */
@Composable
private fun DuplicateBanner(otherId: String, onOpen: (String) -> Unit, onKeepBoth: () -> Unit, onDelete: () -> Unit) {
    val other by remember(otherId) { app.repository.observe(otherId) }.collectAsStateWithLifecycle(null)
    val o = other ?: return // the other one is gone: nothing to compare with
    Card(
        shape = MaterialTheme.shapes.extraLarge,
        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.tertiaryContainer),
        modifier = Modifier.padding(top = 16.dp),
    ) {
        Column(Modifier.padding(start = 20.dp, end = 8.dp, top = 16.dp, bottom = 4.dp)) {
            Text(
                "Looks like a duplicate of ${o.title()}" + (Format.date(o.date)?.let { " ($it)" } ?: ""),
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onTertiaryContainer,
            )
            Row {
                TextButton(onClick = { onOpen(otherId) }) { Text("Open it") }
                TextButton(onClick = onKeepBoth) { Text("Keep both") }
                TextButton(onClick = onDelete) { Text("Delete this") }
            }
        }
    }
}

/** The AI's key details for this paper (a prescription's values, a policy number…). */
@Composable
private fun DetailsCard(details: List<KeyDetail>, onRework: ((String) -> Unit)?, onExport: (List<KeyDetail>, Boolean) -> Unit) {
    val clipboard = LocalClipboard.current
    val scope = rememberCoroutineScope()
    Card(
        shape = MaterialTheme.shapes.extraLarge,
        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainerHighest),
        modifier = Modifier.fillMaxWidth(),
    ) {
        Column(Modifier.padding(start = 20.dp, end = 8.dp, top = 8.dp, bottom = 20.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text("Details", style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.primary, modifier = Modifier.weight(1f))
                // All of them at once, "Label: value" a line.
                IconButton(shapes = IconButtonDefaults.shapes(), onClick = {
                    val text = details.joinToString("\n") { if ('\n' in it.value) "${it.label}:\n${it.value}" else "${it.label}: ${shownDate(it.value)}" }
                    scope.launch { clipboard.setClipEntry(ClipEntry(ClipData.newPlainText("Details", text))) }
                }) { Icon(Icons.Outlined.ContentCopy, contentDescription = "Copy details") }
                ExportButton(all = true) { pdf -> onExport(details, pdf) }
            }
            DetailList(details, Modifier.padding(end = 12.dp), onRework, onExport)
        }
    }
}

/** The paper written out ("Extract all text"): the start of it, or all of it on request. */
@Composable
private fun TextCard(markdown: String, onEdit: () -> Unit) {
    val clipboard = LocalClipboard.current
    val scope = rememberCoroutineScope()
    var all by rememberSaveable { mutableStateOf(false) }
    val lines = markdown.lines()
    val long = lines.size > SHORT_TEXT_LINES
    Card(
        shape = MaterialTheme.shapes.extraLarge,
        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainerHighest),
        modifier = Modifier.fillMaxWidth(),
    ) {
        Column(Modifier.padding(start = 20.dp, end = 8.dp, top = 8.dp, bottom = if (long) 8.dp else 20.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text("Text", style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.primary, modifier = Modifier.weight(1f))
                IconButton(shapes = IconButtonDefaults.shapes(), onClick = onEdit) { Icon(Icons.Outlined.Edit, contentDescription = "Edit text") }
                // As Markdown: pastes as it is into notes apps, docs and chats.
                IconButton(shapes = IconButtonDefaults.shapes(), onClick = {
                    scope.launch { clipboard.setClipEntry(ClipEntry(ClipData.newPlainText("Text", markdown))) }
                }) { Icon(Icons.Outlined.ContentCopy, contentDescription = "Copy text") }
            }
            SelectionContainer {
                Markdown(if (long && !all) lines.take(SHORT_TEXT_LINES).joinToString("\n") else markdown, Modifier.padding(end = 12.dp))
            }
            if (long) {
                TextButton(onClick = { all = !all }) { Text(if (all) "Show less" else "Show all") }
            }
        }
    }
}

private const val SHORT_TEXT_LINES = 12

/** Label over value, tables as tables. Any part can be selected and copied; web addresses open. */
@Composable
internal fun DetailList(
    details: List<KeyDetail>,
    modifier: Modifier = Modifier,
    onRework: ((String) -> Unit)? = null,
    /** These details, as a PDF (true) or a JPG (false); null: no export here. */
    onExport: ((List<KeyDetail>, Boolean) -> Unit)? = null,
) {
    SelectionContainer {
        Column(modifier, verticalArrangement = Arrangement.spacedBy(10.dp)) {
            details.forEach { d ->
                // A Hebrew detail reads from the right.
                CompositionLocalProvider(LocalLayoutDirection provides if (isRtl(d.label + d.value)) LayoutDirection.Rtl else LayoutDirection.Ltr) {
                    Column(Modifier.fillMaxWidth()) {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Text(d.label, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.weight(1f, fill = false))
                            // Rework this one with the AI ("as a table", "in English"): the result replaces it.
                            if (onRework != null) {
                                IconButton(shapes = IconButtonDefaults.shapes(), onClick = { onRework(d.label) }, modifier = Modifier.size(32.dp)) {
                                    Icon(Icons.Outlined.AutoAwesome, contentDescription = "Rework ${d.label} with AI", tint = MaterialTheme.colorScheme.primary, modifier = Modifier.size(16.dp))
                                }
                            }
                            if (onExport != null) ExportButton(all = false, small = true) { pdf -> onExport(listOf(d), pdf) }
                        }
                        val table = tableRows(d.value)
                        if (table != null) DetailTable(table)
                        else Text(withLinks(shownDate(d.value)), style = MaterialTheme.typography.bodyLarge, textAlign = layoutStart(), modifier = Modifier.fillMaxWidth())
                    }
                }
            }
        }
    }
}

/** Export as PDF or JPG, from a small menu. */
@Composable
private fun ExportButton(all: Boolean, small: Boolean = false, onExport: (pdf: Boolean) -> Unit) {
    var open by remember { mutableStateOf(false) }
    Box {
        IconButton(shapes = IconButtonDefaults.shapes(), onClick = { open = true }, modifier = if (small) Modifier.size(32.dp) else Modifier) {
            Icon(
                Icons.Outlined.Share, contentDescription = if (all) "Export details" else "Export",
                tint = if (small) MaterialTheme.colorScheme.primary else LocalContentColor.current,
                modifier = if (small) Modifier.size(16.dp) else Modifier,
            )
        }
        DropdownMenu(expanded = open, onDismissRequest = { open = false }) {
            DropdownMenuItem(text = { Text(if (all) "Export all as PDF" else "Export as PDF") }, onClick = { open = false; onExport(true) })
            DropdownMenuItem(text = { Text(if (all) "Export all as JPG" else "Export as JPG") }, onClick = { open = false; onExport(false) })
        }
    }
}

/** A date the AI wrote as 2027-08-15, in the region's format. */
internal fun shownDate(value: String) = if (Regex("\\d{4}-\\d{2}-\\d{2}").matches(value)) Format.date(value) ?: value else value

/** A table detail: header row bold, lines between rows, scrolls sideways when wide. */
@Composable
internal fun DetailTable(rows: List<List<String>>) {
    // Each column as wide as its longest cell, within reason.
    val widths = rows.first().indices.map { c -> (rows.maxOf { it[c].length } * 8 + 16).coerceIn(56, 240).dp }
    // A Hebrew table reads right to left: first column on the right.
    val rtl = isRtl(rows.flatten().joinToString(""))
    CompositionLocalProvider(LocalLayoutDirection provides if (rtl) LayoutDirection.Rtl else LayoutDirection.Ltr) {
        Column(Modifier.fillMaxWidth().padding(top = 4.dp).horizontalScroll(rememberScrollState())) {
            rows.forEachIndexed { r, cells ->
                if (r > 0) HorizontalDivider(Modifier.width(widths.fold(0.dp) { a, b -> a + b }), color = MaterialTheme.colorScheme.outlineVariant)
                Row(Modifier.padding(vertical = 6.dp)) {
                    cells.forEachIndexed { c, cell ->
                        Text(
                            withLinks(cell),
                            style = if (r == 0) MaterialTheme.typography.labelLarge else MaterialTheme.typography.bodyMedium,
                            modifier = Modifier.width(widths[c]).padding(end = 12.dp),
                        )
                    }
                }
            }
        }
    }
}

internal val URL = Regex("""(?i)\b(?:https?://|www\.)[^\s<>"]+[^\s<>".,;:!?)\]]""")

/** [text] with its web addresses as links. */
@Composable
private fun withLinks(text: String): AnnotatedString {
    val style = TextLinkStyles(SpanStyle(color = MaterialTheme.colorScheme.primary, textDecoration = TextDecoration.Underline))
    return buildAnnotatedString {
        var at = 0
        URL.findAll(text).forEach { m ->
            append(text.substring(at, m.range.first))
            val url = if (m.value.startsWith("www.", ignoreCase = true)) "https://${m.value}" else m.value
            withLink(LinkAnnotation.Url(url, style)) { append(m.value) }
            at = m.range.last + 1
        }
        append(text.substring(at))
    }
}
