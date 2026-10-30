package com.mathmistake.shared.ui

import androidx.compose.runtime.*
import io.ktor.http.encodeURLParameter
import kotlinx.serialization.json.*

internal val familyPermissions = linkedMapOf(
    "read_summary" to "学习摘要（不含私密笔记）",
    "assist_capture" to "协助录入（不计独立练习）",
    "manage_plans" to "安排计划（不能代完成）",
    "read_progress" to "学习进展与诊断（聚合）",
    "read_feedback" to "反馈摘要",
    "companion_work" to "陪伴作答（非独立）",
)
internal fun JsonElement?.familyText(): String = (this as? JsonPrimitive)?.contentOrNull.orEmpty()
internal fun JsonElement?.familyRows(): List<JsonObject> = (this as? JsonArray)?.mapNotNull { it as? JsonObject }.orEmpty()
internal fun JsonElement?.familyScopes(): Set<String> = (this as? JsonArray)?.map { it.familyText() }?.toSet().orEmpty()
internal fun JsonObject.familyItems() = this["items"].familyRows()

/** Explicit online-only consent and assistance, never a learning outbox. */
internal class FamilyModel(
    val identity: String,
    private val currentScope: suspend () -> String?,
    private val storage: LearningStore = LearningStore("family|$identity"),
    private val send: suspend (String, String, JsonObject?) -> JsonObject,
) {
    val draftFields = mutableStateMapOf<String, String>()
    fun durable(key: String) = listOf("capture:", "plan:", "companion:", "proposal:").any { key.startsWith(it) }
    fun saveField(key: String, value: String) {
        if (!durable(key)) return
        draftFields[key] = value
        storage.saveDraft("fields", buildJsonObject { draftFields.forEach { (k, v) -> put(k, v) } })
    }
    fun purgeDrafts() {
        storage.drafts.keys.toList().forEach(storage::discardDraft)
        draftFields.clear()
        pending.keys.filter(::durable).forEach(pending::remove)
    }
    var profile by mutableStateOf(JsonObject(emptyMap()))
    var children by mutableStateOf(emptyList<JsonObject>())
    var relationships by mutableStateOf(emptyList<JsonObject>())
    var invitations by mutableStateOf(emptyList<JsonObject>())
    var audit by mutableStateOf(emptyList<JsonObject>())
    var child by mutableStateOf<JsonObject?>(null)
    var summary by mutableStateOf(JsonObject(emptyMap()))
    var plans by mutableStateOf(emptyList<JsonObject>())
    var sources by mutableStateOf(emptyList<JsonObject>())
    var preview by mutableStateOf(JsonObject(emptyMap()))
    var busy by mutableStateOf(false)
    var error by mutableStateOf<String?>(null)
    var notice by mutableStateOf("")
    val pending = mutableStateMapOf<String, JsonObject>()
    val acknowledged = mutableStateMapOf<String, Int>()
    init {
        storage.drafts.forEach { (key, draft) ->
            if (key == "fields") draft.fields.filterKeys(::durable).forEach { (k, v) -> draftFields[k] = v.familyText() }
            else if (durable(key)) (draft.fields["payload"] as? JsonObject)?.let { pending[key] = it }
        }
    }
    private var code = ""
    private var epoch = 0
    private var activeEpoch: Int? = null
    val childId get() = child?.get("child_id").familyText()
    val accountId get() = identity.substringAfterLast("|")
    fun can(permission: String) = profile["enabled"] == JsonPrimitive(true) &&
        permission in child?.get("granted_scopes").familyScopes()
    fun key(kind: String) = "$kind:${if (kind == "child") "" else childId}"
    fun locked(kind: String) = pending.containsKey(key(kind))
    fun abandon(target: String) {
        storage.discardDraft(target)
        pending.remove(target)
        notice = "已放弃本机重试；服务端可能已保存，请先刷新检查，放弃不会删除服务端数据。"
    }
    fun mayEdit(relation: JsonObject) = relation["child_id"].familyText() == accountId ||
        (relation["managed_child"] == JsonPrimitive(true) && relation["parent_id"].familyText() == accountId)
    fun select(value: JsonObject?) {
        epoch++; child = value; summary = JsonObject(emptyMap()); plans = emptyList(); sources = emptyList()
        error = null; notice = ""
    }
    suspend fun request(path: String, method: String = "GET", body: JsonObject? = null): JsonObject {
        val generation = activeEpoch ?: epoch
        check(currentScope() == identity && generation == epoch) { "账号已改变，请重新打开家庭工作区" }
        val result = send(path, method, body)
        check(currentScope() == identity && generation == epoch) { "家庭上下文已改变" }
        return result
    }
    suspend fun changeCredentials(currentPassword: String, newPassword: String) {
        require(currentPassword.isNotEmpty() && newPassword.encodeToByteArray().size in 12..128) {
            "请填写当前密码，新密码须为 12–128 UTF-8 字节"
        }
        val result = request("/family/credentials/change", "POST", buildJsonObject {
            put("current_password",currentPassword); put("new_password",newPassword)
        })
        check(result["status"] == JsonPrimitive("changed")) { "未确认密码修改，请重新登录检查" }
    }
    suspend fun run(action: suspend () -> Unit) {
        if (busy) return
        val generation = epoch
        activeEpoch = generation
        busy = true; error = null; notice = ""
        try { action() } catch (e: Exception) {
            if (generation == epoch && currentScope() == identity) {
                error = "在线操作失败，输入保留：${e.message}"
            }
        } finally { activeEpoch = null; busy = false }
    }
    suspend fun collection(path: String): JsonObject {
        val items = mutableListOf<JsonObject>()
        val seen = mutableSetOf<String>()
        var cursor = ""
        do {
            check(seen.add(cursor)) { "分页游标重复，请刷新" }
            val page = request("$path?limit=100${if (cursor.isEmpty()) "" else "&cursor=${cursor.encodeURLParameter()}"}")
            items += page.familyItems()
            cursor = page["next_cursor"].familyText()
        } while (cursor.isNotEmpty())
        return buildJsonObject { put("items", JsonArray(items)) }
    }
    suspend fun refresh() {
        val p = request("/family/profile")
        val r = collection("/family/relationships")
        val a = collection("/family/audit")
        val c = if (p["enabled"] == JsonPrimitive(true)) collection("/family/children") else JsonObject(emptyMap())
        val i = if (p["enabled"] == JsonPrimitive(true)) collection("/family/invitations") else JsonObject(emptyMap())
        profile = p; relationships = r.familyItems(); audit = a.familyItems()
        children = c.familyItems(); invitations = i.familyItems()
        child = children.firstOrNull { it["child_id"].familyText() == childId }
        if (child == null) { summary = JsonObject(emptyMap()); plans = emptyList(); sources = emptyList() }
    }
    suspend fun load() = run { refresh() }
    suspend fun enable(name: String, declaration: Boolean) = run {
        require(declaration && name.isNotBlank()) { "请填写称呼并主动确认声明" }
        request("/family/profile", "PUT", buildJsonObject {
            put("display_name", name.trim()); put("guardian_declaration", true)
        })
        refresh()
    }
    suspend fun stableWrite(kind: String, path: String, fields: JsonObject) {
        val target = key(kind)
        val payload = pending.getOrPut(target) { buildJsonObject {
            put("id", randomUuidV4()); fields.forEach { (k, v) -> put(k, v) }
        } }
        if (durable(target)) storage.saveDraft(target, buildJsonObject { put("payload", payload) })
        request(path, "POST", payload)
        storage.discardDraft(target)
        draftFields.keys.filter { it.startsWith("$target:") }.forEach(draftFields::remove)
        storage.saveDraft("fields", buildJsonObject { draftFields.forEach { (k, v) -> put(k, v) } })
        pending.remove(target); acknowledged[target] = (acknowledged[target] ?: 0) + 1
        notice = "服务端已确认保存"
    }
    suspend fun createChild(name: String, grade: Int, declaration: Boolean) = run {
        check(profile["enabled"] == JsonPrimitive(true)) { "请先主动开启家长档案" }
        if (!locked("child")) require(name.isNotBlank() && grade in 1..12 && declaration) {
            "填写昵称、1–12 年级并确认监护声明"
        }
        stableWrite("child", "/family/children", buildJsonObject {
            put("nickname", name.trim()); put("grade", grade); put("guardian_declaration", true)
        })
        refresh()
    }
    suspend fun createInvitation(permissions: Set<String>, relationship: String): JsonObject? {
        var result: JsonObject? = null
        run {
            check(profile["enabled"] == JsonPrimitive(true)) { "请先主动开启家长档案" }
            result = request("/family/invitations", "POST", buildJsonObject {
                put("requested_scopes", JsonArray(permissions.sorted().map(::JsonPrimitive)))
                put("relationship", relationship)
            })
            refresh()
        }
        return result
    }
    fun clearPreview() { preview = JsonObject(emptyMap()); code = "" }
    suspend fun previewCode(value: String) = run {
        clearPreview()
        preview = request("/family/invitations/preview", "POST", buildJsonObject { put("code", value.trim()) })
        code = value.trim()
    }
    suspend fun accept(permissions: Set<String>, confirmed: Boolean) = run {
        require(code.isNotEmpty() && confirmed && preview["requested_scopes"].familyScopes().containsAll(permissions)) {
            "请先预览，再主动选择权限和确认"
        }
        request("/family/invitations/accept", "POST", buildJsonObject {
            put("code", code); put("granted_scopes", JsonArray(permissions.sorted().map(::JsonPrimitive))); put("confirmed", true)
        })
        clearPreview(); refresh()
    }
    suspend fun changeSharing(relation: JsonObject, permissions: Set<String>) = run {
        request("/family/relationships/${relation["id"].familyText()}", "PUT", buildJsonObject {
            put("granted_scopes", JsonArray(permissions.sorted().map(::JsonPrimitive)))
            put("base_updated_at", relation["updated_at"] ?: JsonNull)
        })
        summary = JsonObject(emptyMap()); plans = emptyList(); sources = emptyList()
        refresh()
    }
    suspend fun revoke(path: String) = run {
        request(path, "DELETE")
        summary = JsonObject(emptyMap()); plans = emptyList(); sources = emptyList()
        refresh()
    }
    suspend fun loadSummary() = run {
        check(can("read_summary")) { "未授权学习摘要" }
        summary = request("/family/children/$childId/summary")
    }
    suspend fun loadPlans() = run {
        check(can("manage_plans")) { "未授权计划" }
        plans = request("/family/children/$childId/plans").familyItems()
    }
    suspend fun loadSources(query: String) = run {
        check(can("assist_capture")) { "未授权录入" }
        sources = request("/mistakes?limit=50&q=${query.encodeURLParameter()}").familyItems()
    }
    suspend fun capture(fields: JsonObject) = run {
        check(can("assist_capture")) { "未授权录入" }
        if (!locked("capture") && fields["source_mistake_id"] == null) {
            require((fields["subject_id"] as? JsonPrimitive)?.intOrNull?.let { it > 0 } == true &&
                (fields["content"] as? JsonObject)?.get("stem_text").familyText().isNotBlank()) { "请先选择学科并填写题干" }
        }
        stableWrite("capture", "/family/children/$childId/mistakes", fields)
        notice = "已复制到孩子错题本 · 家长协助 PARENT_ASSISTED，不计独立练习或掌握度"
    }
    suspend fun createPlan(fields: JsonObject) = run {
        check(can("manage_plans")) { "未授权计划" }
        if (!locked("plan")) {
            val name = fields["name"].familyText()
            val date = fields["exam_date"].familyText()
            val minutes = (fields["minutes_per_day"] as? JsonPrimitive)?.intOrNull ?: 0
            require(name.isNotBlank() && name.length <= 100 &&
                Regex("\\d{4}-\\d{2}-\\d{2}").matches(date) && minutes in 5..240) {
                "请填写1–100字名称、有效日期及每天5–240分钟"
            }
        }
        stableWrite("plan", "/family/children/$childId/plans", fields)
        plans = request("/family/children/$childId/plans").familyItems()
    }
}
