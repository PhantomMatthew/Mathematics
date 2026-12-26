package com.exercitare.shared.ui

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.serialization.json.*

internal fun tutorPreviewMatches(preview: JsonObject, routeID: String, previewRouteID: String?, reveal: Boolean, previewReveal: Boolean): Boolean =
    previewRouteID == routeID && previewReveal == reveal && preview["route_id"].familyText() == routeID

internal class TutorRouteUnavailable : Exception("所选模型已下线，请重新选择导师模型")

internal fun requireTutorRoute(options: List<JsonObject>, routeID: String) {
    if (routeID.isNotEmpty() && options.none { it["route_id"].familyText() == routeID }) throw TutorRouteUnavailable()
}

internal fun tutorRouteLabel(options: List<JsonObject>, routeID: String): String =
    options.firstOrNull { it["route_id"].familyText() == routeID }?.get("label").familyText().ifEmpty {
        when {
            routeID.isEmpty() -> "跟随系统设置"
            options.isEmpty() -> "已保存的模型（加载模型列表后显示名称）"
            else -> "所选模型已下线，请重新选择"
        }
    }

@Composable
fun AssistedLearningWorkspace(state: AppState, identity: String, store: LearningStore, mistakeId: String?, onBack: () -> Unit,
    onAssisted:(String,String)->Unit={_,_->}, initialQuestion: String = "") {
    val fields = remember { mutableStateMapOf("source_id" to mistakeId.orEmpty()).apply {
        if (initialQuestion.isNotBlank()) put("message", initialQuestion)
    } }
    val requestIds=remember {mutableMapOf<String,String>()}
    fun stableId(key:String):String {
        if(requestIds.size>=100&&!requestIds.containsKey(key))requestIds.remove(requestIds.keys.first())
        return requestIds.getOrPut(key){randomUuidV4()}
    }
    val sources = remember { mutableStateListOf<JsonObject>() }
    val rubric = remember { mutableStateListOf<JsonObject>() }
    val images = remember { mutableStateMapOf<String,ByteArray>() }
    var sourceData by remember { mutableStateOf<JsonObject?>(null) }
    var tutor by remember { mutableStateOf<JsonObject?>(null) }
    var assessment by remember { mutableStateOf<JsonObject?>(null) }
    var preview by remember { mutableStateOf<JsonObject?>(null) }
    var items by remember { mutableStateOf(emptyList<JsonObject>()) }
    var sourceChoices by remember {mutableStateOf(emptyList<JsonObject>())}
    var kind by remember { mutableStateOf("mistake") }
    var mode by remember { mutableStateOf("handwritten") }
    var decision by remember { mutableStateOf("accepted") }
    var previewKind by remember { mutableStateOf("") }
    var modelOptions by remember { mutableStateOf(emptyList<JsonObject>()) }
    var routeID by remember { mutableStateOf("") }
    var lastRouteID by remember(identity) { mutableStateOf(store.tutorRouteID) }
    var previewRouteID by remember { mutableStateOf<String?>(null) }
    var previewReveal by remember { mutableStateOf(false) }
    var optIn by remember { mutableStateOf(false) }
    var external by remember { mutableStateOf(false) }
    var reveal by remember { mutableStateOf(false) }
    var confirmed by remember { mutableStateOf(false) }
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf("") }
    var deletion by remember { mutableStateOf("") }
    var generation by remember { mutableIntStateOf(0) }
    val foreground by state.focusForeground.collectAsState()
    val scope = rememberCoroutineScope()
    fun text(key: String) = fields[key].orEmpty()
    fun resetPreview() { preview = null; external = false; previewRouteID = null }
    fun clear() {
        generation++; fields.clear(); sources.clear(); rubric.clear(); sourceData = null
        tutor = null; assessment = null; preview = null; items = emptyList()
        modelOptions = emptyList(); routeID = ""; lastRouteID = store.tutorRouteID; previewRouteID = null
        optIn = false; external = false; reveal = false; confirmed = false
        images.clear()
        sourceChoices=emptyList()
        requestIds.clear()
    }
    suspend fun request(path: String, method: String = "GET", body: JsonObject? = null): JsonObject {
        val token = generation
        if (state.notebookScope() != identity) { clear(); kotlin.error("账号或环境已改变") }
        val value = state.notebookRequest(path, method, body, identity)
        if (state.notebookScope() != identity || token != generation) { clear(); kotlin.error("账号或环境已改变") }
        return value
    }
    fun run(action: suspend () -> Unit) {
        if (busy) return
        busy = true; error = ""
        scope.launch {
            try { action() } catch (e: TutorRouteUnavailable) { error = e.message.orEmpty() }
            catch (_: Exception) { error = "请求未完成。请刷新后手动重试；不会自动发送或保存敏感内容。" }
            finally { busy = false }
        }
    }
    fun source() = buildJsonObject {
        put("kind",kind); put("id",text("source_id")); put("text",text("excerpt"))
        if (text("question_id").isNotEmpty()) put("question_id",text("question_id"))
    }
    fun tutorPath(suffix: String = "") = "/learning/tutor/sessions/${tutor?.get("id").familyText()}$suffix"
    suspend fun loadTutorModels() {
        modelOptions = request("/learning/tutor/models")["items"].familyRows()
        if (tutor == null) routeID = lastRouteID
    }
    // 保存过的模型可能已从服务端移除，使用前重新核对，不擅自换成别的模型
    suspend fun ensureTutorRoute(id: String) {
        if (id.isEmpty()) return
        loadTutorModels(); requireTutorRoute(modelOptions, id)
    }
    fun assessmentPath(suffix: String = "") = "/learning/assessments/${assessment?.get("id").familyText()}$suffix"
    @Composable fun Input(key: String, label: String) {
        OutlinedTextField(text(key), {
            fields[key] = it; resetPreview(); if (key == "transcript") confirmed = false
        }, label = { Text(label) }, modifier = Modifier.fillMaxWidth(), enabled = !busy)
    }
    @Composable fun Action(label: String, action: suspend () -> Unit) {
        OutlinedButton(onClick = { run(action) }, enabled = !busy) { Text(label) }
    }
    @Composable fun Json(value: JsonElement) { SelectionContainer { Text(value.toString()) } }
    LaunchedEffect(identity) {
        while (true) { delay(1000); if (state.notebookScope() != identity) clear() }
    }
    LaunchedEffect(foreground) { if (!foreground) clear() }
    DisposableEffect(identity) { onDispose { clear() } }
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(20.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Text("本人引导对话 / 暂定分步评估", style = MaterialTheme.typography.headlineSmall)
        OutlinedButton(onClick = { clear(); onBack() }) { Text("返回并清除本机敏感内容") }
        Text("仅本人在线使用；默认不向 AI 发送。每次先预览完整外发载荷并确认。AI 辅助、人工自审与认证评阅不同，绝不改变认证掌握度。历史最多20轮，90天保留；每日共享40次调用。后台 / 关闭页面清本机内容。")
        if (busy) LinearProgressIndicator(Modifier.fillMaxWidth())
        if (error.isNotEmpty()) Text(error,color=MaterialTheme.colorScheme.error)
        Row { Checkbox(optIn,{ optIn=it; resetPreview() }); Text("本人明确选择使用 AI 引导（外发仍需逐次预览）") }
        Row { listOf("mistake","work","paper","lesson").forEach { value ->
            FilterChip(kind==value,{kind=value;sourceData=null;resetPreview()},label={Text(value)})
        } }
        Input("source_id","本人授权来源 UUID（评估仅本人错题）")
        Input("question_id","试卷题目 UUID（仅 paper）")
        Action("列出可选择的本人授权来源（最多20条）"){
            val root=mapOf("mistake" to "/mistakes","work" to "/learning/works","paper" to "/learning/papers","lesson" to "/knowledge/content").getValue(kind)
            sourceChoices=request("$root?limit=20${if(kind=="lesson")"&scope=published" else ""}")["items"].familyRows()
        }
        sourceChoices.forEach{item->
            Action("选择 ${item["id"].familyText()}"){
                fields["source_id"]=item["id"].familyText();sourceData=null;resetPreview()
            }
        }
        Action("在线读取所选来源") {
            val root=mapOf("mistake" to "/mistakes","work" to "/learning/works","paper" to "/learning/papers","lesson" to "/knowledge/content").getValue(kind)
            require(Regex("[0-9a-fA-F-]{36}").matches(text("source_id")))
            sourceData=request("$root/${text("source_id")}"); resetPreview()
        }
        sourceData?.let { value ->
            Text("仅选择已显示题干 / 材料 / 本人过程；不自动包含参考答案与图像")
            val visible=when(kind){
                "mistake"->(value["content"] as? JsonObject)?:value
                "paper"->JsonObject(value+value["questions"].familyRows().firstOrNull{it["id"].familyText()==text("question_id")}.orEmpty())
                else->value
            }
            val safeKeys=when(kind){
                "mistake"->listOf("stem_text","material","images")
                "work"->listOf("answer","steps")
                "paper"->listOf("materials","stem_text","material")
                else->listOf("title","explanation","practice_prompt")
            }
            safeKeys.forEach { key ->
                visible[key]?.let { Text(key); Json(it) }
            }
        }
        Input("excerpt","明确选择的授权原文（最多4000字）")
        Action("加入对话来源（最多4个 / 共8000字）") {
            check(sourceData!=null && text("excerpt").isNotBlank() && text("excerpt").length<=4000 &&
                sources.size<4 && sources.sumOf { it["text"].familyText().length }+text("excerpt").length<=8000)
            sources.add(source());resetPreview()
        }
        Json(JsonArray(sources))
        Action("清空所选来源") { sources.clear();resetPreview() }
        Action("加载 / 刷新导师模型") { loadTutorModels() }
        if (modelOptions.isNotEmpty() && modelOptions.none { it["route_id"].familyText()==routeID })
            Text(tutorRouteLabel(modelOptions,routeID),color=MaterialTheme.colorScheme.error)
        modelOptions.forEach { option ->
            val id=option["route_id"].familyText()
            FilterChip(routeID==id,{
                if(tutor==null) {
                    routeID=id;lastRouteID=id;store.saveTutorRouteID(id);resetPreview()
                } else run {
                    tutor=request(tutorPath("/model"),"PUT",buildJsonObject {put("route_id",id)})
                    routeID=id;lastRouteID=id;store.saveTutorRouteID(id);resetPreview()
                }
            },label={Text("导师模型：${option["label"].familyText()} · ${option["provider"].familyText()}/${option["model"].familyText()}")},enabled=!busy)
        }
        Action("创建本人引导对话") {
            check(optIn && sources.isNotEmpty())
            ensureTutorRoute(lastRouteID)
            val key="create_tutor:${JsonArray(sources)}"
            tutor=request("/learning/tutor/sessions","POST",buildJsonObject {
                put("id",stableId(key));put("sources",JsonArray(sources));put("opt_in",true);put("route_id",lastRouteID)
            });routeID=tutor?.get("route_id").familyText();requestIds.remove(key);resetPreview()
        }
        Action("读取本人对话历史") { items=request("/learning/tutor/sessions")["items"].familyRows() }
        items.filter { it["mode"]==null }.forEach { item ->
            Action("打开对话 ${item["id"].familyText()}") {
                tutor=request("/learning/tutor/sessions/${item["id"].familyText()}");routeID=tutor?.get("route_id").familyText();resetPreview()
            }
        }
        tutor?.let { value ->
            Text("AI 辅助回答、引用与不确定性：请核对来源，不计认证掌握")
            Text("当前路由：${tutorRouteLabel(modelOptions,routeID)}；回答中的 provenance 展示实际模型")
            Json(value)
            val speechSources=value["messages"].familyRows().filter { it["role"]==JsonPrimitive("assistant") }
                .mapIndexedNotNull { index,message -> (message["text"] as? JsonPrimitive)?.contentOrNull?.let { "对话 $index" to it } }.toMap()
            MaterialSpeechControls(state,speechSources,sameAccount={state.notebookScope()==identity})
            Input("message","本轮问题（最多2000字）")
            Row { Checkbox(reveal,{reveal=it;resetPreview()});Text("本轮明确请求揭示答案（默认只引导）") }
            Action("预览本轮完整外发载荷") {
                check(optIn) {"先由本人明确选择使用 AI 引导"}
                ensureTutorRoute(routeID)
                preview=request(tutorPath("/preview"),"POST",buildJsonObject {
                    put("message",text("message"));put("reveal_answer",reveal)
                });previewKind="tutor";previewRouteID=routeID;previewReveal=reveal;external=false
            }
            Input("message_id","需纠正 / 标记消息的 request UUID")
            Input("correction","纠正说明（最多2000字）")
            Action("提交本人纠正") {
                request(tutorPath("/feedback"),"POST",buildJsonObject {
                    put("message_id",text("message_id"));put("kind","correction");put("text",text("correction"))
                })
            }
            OutlinedButton(onClick={deletion="tutor"},enabled=!busy) { Text("删除当前对话") }
        }
        HorizontalDivider()
        Text("当前本人错题：原图仅证据引用，不自动外发；先逐字核对 OCR 文本再评分。口述 / 实验 / 实践只做人工检查清单，不支持 AI 自动评分，不录音。")
        Row { listOf("handwritten","oral","lab","practical").forEach { value ->
            FilterChip(mode==value,{mode=value;resetPreview()},label={Text(value)})
        } }
        Action("创建本人错题暂定评估") {
            check(kind=="mistake" && sourceData!=null && text("excerpt").isNotBlank())
            val key="create_assessment:${source()}:$mode"
            assessment=request("/learning/assessments","POST",buildJsonObject {
                put("id",stableId(key));put("source",source());put("mode",mode)
            })
            requestIds.remove(key)
            fields["transcript"]=assessment?.get("transcript").familyText().ifEmpty { assessment?.get("original_transcript").familyText() }
            rubric.clear();confirmed=false;resetPreview()
        }
        Action("读取本人评估列表") {items=request("/learning/assessments")["items"].familyRows()}
        items.filter { it["mode"]!=null }.forEach { item ->
            Action("打开评估 ${item["id"].familyText()}") {
                assessment=request("/learning/assessments/${item["id"].familyText()}")
                fields["transcript"]=assessment?.get("transcript").familyText()
                rubric.clear();rubric.addAll(assessment?.get("rubric").familyRows());confirmed=false;resetPreview()
            }
        }
        assessment?.let { value ->
            Text("暂定逐步分数、引用、不确定 / 不支持项、人工复核分别展示，不是认证")
            Text("OCR 可能来自模拟 / 未知供应商；手写能力未经验证。无已完成 OCR 时必须本人录入，不能把人工输入标作识别结果。")
            Json(value)
            (value["images"] as? JsonArray)?.map{it.familyText()}?.forEach { reference ->
                Text("本人原始图像：$reference（不会发送给模型）")
                images[reference]?.let { SheetImagePreview(it,0) } ?: Action("明确读取受保护原始图像") {
                    val token=generation
                    val bytes=state.notebookImage(reference,identity)
                    if(token==generation && state.notebookScope()==identity)images[reference]=bytes
                }
            }
            Input("transcript","可编辑 OCR / 本人文字（最多12000字）；先对照原始图像")
            Row {Checkbox(confirmed,{confirmed=it});Text("我已逐字核对原始证据")}
            Action("提交本人确认文字") {
                check(confirmed)
                assessment=request(assessmentPath("/transcription"),"PUT",buildJsonObject {
                    put("text",text("transcript"));put("confirmed",true)
                });resetPreview()
            }
            Input("criterion","用户声明步骤评分标准 / 检查项")
            Input("max_points","此项满分（0–1000）")
            Action("加入评分步骤（最多30项）") {
                val points=text("max_points").toDouble()
                require(points.isFinite() && points in 0.0..1000.0 && rubric.size<30 && text("criterion").isNotBlank())
                rubric.add(buildJsonObject {put("id",randomUuidV4());put("criterion",text("criterion"));put("max_points",points)})
                resetPreview()
            }
            Json(JsonArray(rubric))
            Action("保存用户声明量规 / 检查清单") {
                assessment=request(assessmentPath("/rubric"),"PUT",buildJsonObject {
                    put("steps",JsonArray(rubric));put("declaration","user_declared")
                });resetPreview()
            }
            if (value["mode"]==JsonPrimitive("handwritten")) Action("预览 AI 暂定评分完整载荷") {
                check(confirmed && text("transcript")==value["transcript"].familyText()) {"先核对并提交当前文字"}
                preview=request(assessmentPath("/preview"),"POST",buildJsonObject {});previewKind="assessment";previewRouteID=null;external=false
            }
            Input("assessment_feedback","对暂定评估的纠正 / 问题")
            Action("提交评估反馈") { request(assessmentPath("/feedback"),"POST",buildJsonObject {put("text",text("assessment_feedback"))}) }
            Text("本人手动决定（不是教师 / 专家认证）")
            Row { listOf("accepted","rejected","revised").forEach { value ->
                FilterChip(decision==value,{decision=value},label={Text(value)})
            } }
            Input("manual_note","本人手动复核说明")
            rubric.forEachIndexed { index,step ->
                Text("${step["criterion"].familyText()} · 满分 ${step["max_points"]}")
                Input("points_$index","本人暂定分数（留空表示未知）")
                Input("evidence_$index","此步骤原始证据 / 人工检查说明")
            }
            Action("明确保存本人手动复核（与 AI 分数分开）") {
                check(confirmed && text("transcript")==value["transcript"].familyText()) {"先核对并提交当前文字"}
                assessment=request(assessmentPath("/finalize"),"POST",buildJsonObject {
                    put("decision",decision);put("note",text("manual_note"))
                    put("steps",JsonArray(rubric.mapIndexed { index,step -> buildJsonObject {
                        put("id",step["id"]!!);put("evidence",text("evidence_$index"))
                        put("points",if(text("points_$index").isBlank()) JsonNull else JsonPrimitive(text("points_$index").toDouble().also {require(it.isFinite())}))
                    }}))
                });resetPreview()
            }
            OutlinedButton(onClick={deletion="assessment"},enabled=!busy) {Text("删除当前评估")}
        }
        preview?.let { value ->
            Text("本次实际完整外发载荷与模型披露")
            if(previewKind=="tutor")Text("本次模型：${value["model_label"].familyText()} · ${value["provider"].familyText()}/${value["model"].familyText()}")
            Json(value)
            Row {Checkbox(external,{external=it});Text("已检查本次载荷，明确同意本次外发")}
            Action("仅发送本次已预览请求") {
                check(external && value["preview_token"]!=null)
                check(previewKind!="tutor" || tutorPreviewMatches(value,routeID,previewRouteID,reveal,previewReveal)) {"模型或回答模式已变化，请重新预览"}
                val body=buildJsonObject {
                    put("request_id",stableId("$previewKind:${value["preview_token"]}"));put("preview_token",value["preview_token"]!!);put("external_consent",true)
                    if(previewKind=="tutor"){put("message",text("message"));put("reveal_answer",reveal)}
                }
                if(previewKind=="tutor") {
                    tutor=request(tutorPath("/messages"),"POST",body)
                    tutor?.get("sources").familyRows().forEach{source->onAssisted(source["kind"].familyText(),source["id"].familyText())}
                }else {
                    assessment=request(assessmentPath("/grade"),"POST",body)
                    (assessment?.get("source") as? JsonObject)?.let{source->onAssisted(source["kind"].familyText(),source["id"].familyText())}
                }
                resetPreview()
            }
        }
        OutlinedButton(onClick={deletion="all_tutor"},enabled=!busy){Text("删除全部本人对话")}
        OutlinedButton(onClick={deletion="all_assessment"},enabled=!busy){Text("删除全部本人暂定评估")}
        OutlinedButton(onClick={clear()}){Text("清除本机敏感内容")}
    }
    if(deletion.isNotEmpty()) AlertDialog(onDismissRequest={deletion=""},title={Text("明确删除？")},
        text={Text("不删除原错题，不会恢复共享。")},confirmButton={TextButton(onClick={
            val target=deletion;deletion=""
            run {
                val path=when(target) {"tutor"->tutorPath();"assessment"->assessmentPath();"all_tutor"->"/learning/tutor/sessions";else->"/learning/assessments"}
                request(path,"DELETE");clear()
            }
        }){Text("确认删除")}},dismissButton={TextButton(onClick={deletion=""}){Text("取消")}})
}
