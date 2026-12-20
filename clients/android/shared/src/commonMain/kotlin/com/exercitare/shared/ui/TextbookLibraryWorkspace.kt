package com.exercitare.shared.ui

import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.unit.dp
import com.exercitare.shared.profile.decodeImageBitmap
import com.exercitare.shared.textbook.*
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.IO
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

@Composable
fun TextbookLibraryWorkspace(state: AppState, onAskTutor: (String) -> Unit) {
    var tab by remember { mutableIntStateOf(0) }
    Column(Modifier.fillMaxSize()) {
        TabRow(selectedTabIndex = tab) {
            Tab(selected = tab == 0, onClick = { tab = 0 }, text = { Text("教材") })
            Tab(selected = tab == 1, onClick = { tab = 1 }, text = { Text("笔记与档案") })
        }
        when (tab) {
            0 -> TextbookLibraryPage(state, onAskTutor)
            else -> NotebookWorkspace(state, initialSection = "notebooks")
        }
    }
}

@Composable
fun TextbookLibraryPage(state: AppState, onAskTutor: (String) -> Unit) {
    val token by state.token.collectAsState()
    val accountScope by produceState<String?>(initialValue = null, token?.accessToken) {
        value = state.notebookScope()
    }
    val currentScope = accountScope
    if (currentScope == null) {
        Column(Modifier.fillMaxSize().padding(16.dp)) {
            CircularProgressIndicator()
            Text("正在载入教材库")
        }
        return
    }
    val repository = remember(currentScope) { TextbookLibraries.get(currentScope) }
    val scope = rememberCoroutineScope()
    var loaded by remember { mutableStateOf(false) }
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    var selected by remember { mutableStateOf<TextbookItem?>(null) }
    var query by remember { mutableStateOf("") }
    var revision by remember { mutableIntStateOf(0) }
    LaunchedEffect(currentScope) { selected = null }
    fun askTutor(item: TextbookItem, paragraph: String) {
        onAskTutor("请讲解教材《${item.name}》中的这段内容：\n\n$paragraph")
    }
    val picker = rememberTextbookFilePicker(
        onFiles = { files ->
            if (busy) return@rememberTextbookFilePicker
            scope.launch {
                busy = true; error = null
                var imported = 0
                try {
                    files.forEach { source ->
                        selected = withContext(Dispatchers.IO) { repository.import(source) }
                        imported++
                    }
                } catch (cause: Throwable) {
                    error = cause.message ?: "教材导入失败"
                }
                revision++
                busy = false
            }
        },
        onError = { error = it },
    )
    LaunchedEffect(repository) {
        withContext(Dispatchers.IO) { repository.load() }
        revision++
        loaded = true
    }

    Column(Modifier.fillMaxSize().padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            OutlinedTextField(
                value = query,
                onValueChange = { query = it },
                modifier = Modifier.weight(1f),
                singleLine = true,
                label = { Text("检索教材与 OCR 文字") },
            )
            Button(onClick = picker, enabled = !busy && loaded) { Text(if (busy) "正在导入" else "导入教材") }
        }
        error?.let { Text(it, color = MaterialTheme.colorScheme.error) }
        if (!loaded) {
            CircularProgressIndicator()
            return@Column
        }
        revision.let {
            BoxWithConstraints(Modifier.fillMaxSize()) {
                val wide = maxWidth >= 760.dp
                if (wide) {
                    Row(Modifier.fillMaxSize()) {
                        Box(Modifier.width(290.dp)) { TextbookList(repository, query, selected, { selected = it; query = "" }, {
                            scope.launch {
                                withContext(Dispatchers.IO) { repository.delete(it) }
                                if (selected?.id == it.id) selected = null
                                revision++
                            }
                        }, ::askTutor) }
                        VerticalDivider()
                        Box(Modifier.weight(1f)) {
                            selected?.let { TextbookReader(repository, it) } ?: Text("选择一份教材开始阅读", Modifier.align(Alignment.Center))
                        }
                    }
                } else if (selected == null || query.isNotBlank()) {
                    TextbookList(repository, query, selected, { selected = it; query = "" }, {
                        scope.launch {
                            withContext(Dispatchers.IO) { repository.delete(it) }
                            if (selected?.id == it.id) selected = null
                            revision++
                        }
                    }, ::askTutor)
                } else {
                    Column {
                        TextButton(onClick = { selected = null }) { Text("返回教材列表") }
                        TextbookReader(repository, selected!!)
                    }
                }
            }
        }
    }
}

@Composable
private fun TextbookList(
    repository: TextbookRepository,
    query: String,
    selected: TextbookItem?,
    onSelect: (TextbookItem) -> Unit,
    onDelete: (TextbookItem) -> Unit,
    onAsk: (TextbookItem, String) -> Unit,
) {
    val results = searchTextbooks(repository.items, query)
    if (query.isNotBlank()) {
        if (results.isEmpty()) {
            Text("没有匹配的教材内容", Modifier.padding(16.dp))
            return
        }
        LazyColumn(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            items(results, key = { "${it.item.id}:${it.index}" }) { result ->
                Card(onClick = { onSelect(result.item) }) {
                    Column(Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        Text(result.item.name, style = MaterialTheme.typography.titleSmall)
                        Text(result.paragraph, style = MaterialTheme.typography.bodySmall, maxLines = 4)
                        TextButton(onClick = { onAsk(result.item, result.paragraph) }) { Text("用这段内容问 AI 导师") }
                    }
                }
            }
        }
        return
    }
    if (repository.items.isEmpty()) {
        Text("导入 PDF、Markdown、TXT 或图片教材。\n图片使用本机 OCR 建立可检索文字。", Modifier.padding(16.dp))
        return
    }
    LazyColumn(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        items(repository.items, key = { it.id }) { item ->
            Card(
                onClick = { onSelect(item) },
                colors = if (selected?.id == item.id) CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.primaryContainer) else CardDefaults.cardColors(),
            ) {
                Row(Modifier.padding(14.dp), verticalAlignment = Alignment.CenterVertically) {
                    Column(Modifier.weight(1f)) {
                        Text(item.name, style = MaterialTheme.typography.titleSmall)
                        Text("${item.paragraphs.size} 个可检索段落", style = MaterialTheme.typography.bodySmall)
                    }
                    TextButton(onClick = { onDelete(item) }) { Text("删除") }
                }
            }
        }
    }
}

@Composable
private fun TextbookReader(repository: TextbookRepository, item: TextbookItem) {
    Column(Modifier.fillMaxSize()) {
        Text(item.name, style = MaterialTheme.typography.titleLarge, modifier = Modifier.padding(12.dp))
        when (item.kind) {
            TextbookKind.PDF -> PdfTextbookReader(repository.pathFor(item))
            TextbookKind.IMAGE -> ImageTextbookReader(repository.fileFor(item), item.paragraphs)
            TextbookKind.TEXT -> SelectionContainer {
                LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(20.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
                    items(item.paragraphs) { Text(it, style = MaterialTheme.typography.bodyLarge) }
                }
            }
        }
    }
}

@Composable
private fun PdfTextbookReader(path: String) {
    var page by remember(path) { mutableIntStateOf(0) }
    var count by remember(path) { mutableIntStateOf(0) }
    var error by remember(path) { mutableStateOf<String?>(null) }
    LaunchedEffect(path) {
        runCatching { withContext(Dispatchers.IO) { textbookPdfPageCount(path) } }
            .onSuccess { count = it }.onFailure { error = it.message }
    }
    val image by produceState<ImageBitmap?>(initialValue = null, path, page, count) {
        if (count > 0) value = withContext(Dispatchers.IO) { renderTextbookPdfPage(path, page) }
    }
    Column(Modifier.fillMaxSize(), horizontalAlignment = Alignment.CenterHorizontally) {
        error?.let { Text(it, color = MaterialTheme.colorScheme.error) }
        Row(verticalAlignment = Alignment.CenterVertically) {
            TextButton(onClick = { page-- }, enabled = page > 0) { Text("上一页") }
            Text(if (count > 0) "第 ${page + 1} / $count 页" else "正在打开 PDF")
            TextButton(onClick = { page++ }, enabled = page + 1 < count) { Text("下一页") }
        }
        image?.let {
            Image(it, "PDF 第 ${page + 1} 页", modifier = Modifier.fillMaxSize(), contentScale = ContentScale.Fit)
        } ?: if (error == null) {
            CircularProgressIndicator()
        } else {
            Unit
        }
    }
}

@Composable
private fun ImageTextbookReader(bytes: ByteArray, paragraphs: List<String>) {
    val bitmap = remember(bytes) { decodeImageBitmap(bytes) }
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp), verticalArrangement = Arrangement.spacedBy(16.dp)) {
        bitmap?.let {
            Image(it, "导入教材图片", modifier = Modifier.fillMaxWidth(), contentScale = ContentScale.Fit)
        } ?: Text("当前系统无法解码这张图片")
        if (paragraphs.isNotEmpty()) {
            Text("OCR 文字", style = MaterialTheme.typography.titleMedium)
            SelectionContainer {
                Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    paragraphs.forEach { Text(it) }
                }
            }
        }
    }
}
