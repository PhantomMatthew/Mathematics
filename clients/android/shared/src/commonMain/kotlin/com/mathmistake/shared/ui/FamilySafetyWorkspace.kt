package com.mathmistake.shared.ui

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.serialization.json.*

@Composable
internal fun FamilySafetyWorkspace(state: AppState, model: FamilyModel, onBack: () -> Unit) {
    val fields=remember {mutableStateMapOf<String,String>()}
    val requestIds=remember {mutableMapOf<String,String>()}
    fun stableId(key:String):String {
        if(requestIds.size>=100&&!requestIds.containsKey(key))requestIds.remove(requestIds.keys.first())
        return requestIds.getOrPut(key){randomUuidV4()}
    }
    var codes by remember {mutableStateOf(emptyList<String>())}
    var status by remember {mutableStateOf<JsonObject?>(null)}
    var capabilities by remember {mutableStateOf<JsonObject?>(null)}
    var selected by remember {mutableStateOf<JsonObject?>(null)}
    var cases by remember {mutableStateOf(emptyList<JsonObject>())}
    var cursor by remember {mutableStateOf<String?>(null)}
    var operatorQueue by remember {mutableStateOf(false)}
    var busy by remember {mutableStateOf(false)}
    var error by remember {mutableStateOf("")}
    var confirmation by remember {mutableStateOf("")}
    var generation by remember {mutableIntStateOf(0)}
    val foreground by state.focusForeground.collectAsState()
    val coroutine=rememberCoroutineScope()
    val operatorReady=capabilities?.get("human_review_ready")==JsonPrimitive(true) &&
        capabilities?.get("is_operator")==JsonPrimitive(true)
    fun text(key:String)=fields[key].orEmpty()
    fun root()=if(operatorQueue) "/family/operator/cases" else "/family/cases"
    fun clear(){
        operatorQueue=false
        requestIds.clear()
        generation++;fields.clear();codes=emptyList();status=null;capabilities=null
        selected=null;cases=emptyList();cursor=null
    }
    suspend fun request(path:String,method:String="GET",body:JsonObject?=null):JsonObject{
        val token=generation
        val value=model.request(path,method,body)
        if(token!=generation || state.notebookScope()!=model.identity){clear();kotlin.error("账号或环境已改变")}
        return value
    }
    fun run(action:suspend ()->Unit){
        if(busy)return
        busy=true;error=""
        coroutine.launch{
            try{action()}catch(_:Exception){error="请求未完成。请刷新后手动重试；不会自动保存密码、恢复码或争议信息。"}
            finally{busy=false}
        }
    }
    suspend fun list(next:Boolean=false){
        if(next&&cursor==null)return
        val value=request("${root()}?limit=20${if(next) "&cursor=$cursor" else ""}")
        cases=(if(next) cases else emptyList())+value["items"].familyRows()
        cursor=value["next_cursor"].familyText().ifEmpty{null}
    }
    suspend fun mutate(suffix:String,decision:String?=null){
        val reason=text("reason").trim();val reference=text("external_reference").trim()
        require(reason.length in 1..2000 && Regex("[A-Za-z0-9._:-]{0,200}").matches(reference))
        val value=selected?:kotlin.error("先读取案件")
        selected=request("${root()}/${value["id"].familyText()}/$suffix","POST",buildJsonObject{
            put("request_id",stableId("${root()}:${value["id"]}:${value["revision"]}:$suffix:$reason:$reference:$decision"));put("expected_revision",value["revision"]!!)
            put("reason",reason)
            if(suffix!="request-information")put("external_reference",reference)
            if(decision!=null)put("decision",decision)
        })
    }
    @Composable fun Input(key:String,label:String){
        OutlinedTextField(text(key),{fields[key]=it},label={Text(label)},modifier=Modifier.fillMaxWidth(),enabled=!busy)
    }
    @Composable fun Action(label:String,action:suspend ()->Unit){
        OutlinedButton(onClick={run(action)},enabled=!busy){Text(label)}
    }
    LaunchedEffect(model.identity){
        while(true){delay(1000);if(state.notebookScope()!=model.identity)clear()}
    }
    LaunchedEffect(foreground){if(!foreground)clear()}
    DisposableEffect(model.identity){onDispose{clear()}}
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(20.dp),
        verticalArrangement=Arrangement.spacedBy(12.dp)){
        Text("本人恢复码 / 有界家庭争议",style=MaterialTheme.typography.headlineSmall)
        OutlinedButton(onClick={clear();onBack()}){Text("返回并清除本机敏感内容")}
        if(busy)LinearProgressIndicator(Modifier.fillMaxWidth())
        if(error.isNotEmpty())Text(error,color=MaterialTheme.colorScheme.error)
        Text("恢复码仅独立账号本人管理，以当前密码验证。只显示一次，不保存、不自动复制、不同步、不写日志。请本人离线安全保管；家长不能重置。")
        Action("读取本人恢复码状态"){status=request("/family/recovery")}
        status?.let{Text("剩余 ${it["remaining"]} · 需重新生成 ${it["regenerate_required"]}")}
        OutlinedTextField(text("password"),{fields["password"]=it},label={Text("本人当前密码")},
            keyboardOptions=KeyboardOptions(keyboardType=KeyboardType.Password,autoCorrectEnabled=false),
            visualTransformation=PasswordVisualTransformation(),enabled=!busy)
        OutlinedButton(onClick={confirmation="generate"},enabled=!busy){Text("验证当前密码并生成 / 替换恢复码")}
        if(codes.isNotEmpty()){
            Text("仅显示本次；后台、关闭、清除或账号改变后无法再查看。不要发给家长或他人。")
            codes.forEach{SelectionContainer{Text(it)}}
            OutlinedButton(onClick={codes=emptyList()}){Text("已自行安全保管，立即隐藏")}
        }
        OutlinedButton(onClick={confirmation="revoke"},enabled=!busy){Text("验证当前密码并撤销全部恢复码")}
        HorizontalDivider()
        Text("有界家庭争议记录：不核验法律身份、不提交原始证件、不承诺外部调查。决定和申诉永远不恢复共享权限。保留最多365天，仅参与人与实际配置操作员访问。")
        Action("读取实际人工处理能力"){capabilities=request("/family/cases/capabilities")}
        capabilities?.let{Text("人工处理可用 ${it["human_review_ready"]} · ${it["blocked_message"].familyText()}")}
        if(operatorReady)Row{
            Switch(operatorQueue,{operatorQueue=it;cases=emptyList();selected=null;cursor=null},enabled=!busy)
            Text("实际配置操作员工作队列")
        }
        Action(if(operatorQueue)"刷新实际操作员队列" else "读取本人争议案件"){list()}
        cases.forEach{item->
            Action("${item["id"].familyText()} · ${item["status"].familyText()} · 版本 ${item["revision"]}"){
                selected=request("/family/cases/${item["id"].familyText()}")
            }
        }
        if(cursor!=null)Action("下一页（每页20条）"){list(true)}
        Input("dispute_id","已有家庭争议 UUID（创建案件）")
        Input("reason","事实说明（1–2000字，不含证件或秘密）")
        Input("external_reference","可选外部参考编号（无URL/原始文档，最多200字符）")
        if(!operatorQueue)Action("明确提交本人已有争议案件"){
            val reason=text("reason").trim();val reference=text("external_reference").trim()
            require(reason.length in 1..2000 && Regex("[A-Za-z0-9._:-]{0,200}").matches(reference))
            selected=request("/family/cases","POST",buildJsonObject{
                put("id",stableId("case:${text("dispute_id")}:$reason:$reference"))
                put("request_id",stableId("create:${text("dispute_id")}:$reason:$reference"));put("dispute_id",text("dispute_id"))
                put("reason",reason);put("external_reference",reference)
            })
        }
        selected?.let{value->
            SelectionContainer{Text(value.toString())}
            Text("不代表法律核验；共享权限保持关闭，不自动恢复。每位参与人最多一次申诉。")
            if(!operatorQueue){
                Action("明确补充事实"){mutate("information")}
                OutlinedButton(onClick={confirmation="appeal"},enabled=!busy){Text("明确申诉（一次）")}
            }
            if(operatorQueue&&operatorReady){
                Action("操作员受理当前版本"){
                    selected=request("/family/operator/cases/${value["id"].familyText()}/accept","POST",buildJsonObject{
                        put("request_id",stableId("accept:${value["id"]}:${value["revision"]}"));put("expected_revision",value["revision"]!!)
                    })
                }
                Action("操作员要求补充信息"){mutate("request-information")}
                OutlinedButton(onClick={confirmation="uphold_restriction"},enabled=!busy){Text("操作员决定：维持限制")}
                OutlinedButton(onClick={confirmation="close_no_finding"},enabled=!busy){Text("操作员决定：未作认定并关闭")}
            }
        }
        OutlinedButton(onClick={clear()}){Text("清除本机敏感内容")}
    }
    if(confirmation.isNotEmpty())AlertDialog(onDismissRequest={confirmation=""},title={Text("本人明确确认")},
        text={Text("生成使旧恢复码失效，新码只显示一次。撤销不生成新码。争议决定不作法律认定，永远不恢复共享权限。")},
        confirmButton={TextButton(onClick={
            val command=confirmation;confirmation=""
            run{
                if(command=="generate"||command=="revoke"){
                    codes=emptyList()
                    try{
                        val value=request(if(command=="generate")"/family/recovery-codes" else "/family/recovery-codes/revoke","POST",
                            buildJsonObject{put("current_password",text("password"))})
                        if(command=="generate")codes=(value["codes"] as? JsonArray)?.map{it.familyText()}.orEmpty()
                        status=buildJsonObject{
                            put("remaining",value["remaining"]?:JsonNull)
                            put("regenerate_required",value["regenerate_required"]?:JsonNull)
                        }
                    }finally{fields["password"]=""}
                }else if(command=="appeal")mutate("appeals")
                else if(operatorReady&&operatorQueue)mutate("decision",command)
            }
        }){Text("确认")}},dismissButton={TextButton(onClick={confirmation=""}){Text("取消")}})
}
