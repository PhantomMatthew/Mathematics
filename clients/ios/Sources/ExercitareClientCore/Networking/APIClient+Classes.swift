import Foundation

// MARK: - 教材版本（openapi.yaml /knowledge/curricula*、/knowledge/points/{id}/mappings）

extension APIClient {
    /// 教材版本列表 + 当前用户各学科选择
    public func getCurricula() async throws -> CurriculaOverview {
        try await request(path: "/knowledge/curricula", method: "GET", body: nil as Empty?, authorized: true)
    }

    /// 设置/清除某学科的教材版本（curriculumID=0 清除）；返回更新后的全部选择
    public func setCurriculumSelection(subjectID: Int, curriculumID: Int) async throws -> [CurriculumSelection] {
        struct Body: Encodable {
            let subjectID: Int
            let curriculumID: Int
            enum CodingKeys: String, CodingKey {
                case subjectID = "subject_id"
                case curriculumID = "curriculum_id"
            }
        }
        struct Response: Decodable { let selections: [CurriculumSelection]? }
        let response: Response = try await request(
            path: "/knowledge/curricula/selection", method: "PUT",
            body: Body(subjectID: subjectID, curriculumID: curriculumID), authorized: true
        )
        return response.selections ?? []
    }

    /// 知识点在其他教材版本中的等价/部分对应知识点
    public func getKnowledgeMappings(id: Int64) async throws -> KnowledgePointMappings {
        try await request(path: "/knowledge/points/\(id)/mappings", method: "GET", body: nil as Empty?, authorized: true)
    }
}

// MARK: - 班级/教师端（openapi.yaml org 标签；在线专用，不属于同步 SSOT）

extension APIClient {
    private struct Items<T: Decodable>: Decodable {
        let items: [T]?
    }

    private func get<T: Decodable>(_ path: String, query: [URLQueryItem] = []) async throws -> T {
        try await request(path: path, method: "GET", query: query, body: nil as Empty?, authorized: true)
    }

    private func list<T: Decodable>(_ path: String, query: [URLQueryItem] = []) async throws -> [T] {
        let response: Items<T> = try await get(path, query: query)
        return response.items ?? []
    }

    private func segment(_ raw: String) -> String {
        raw.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? raw
    }

    // org

    public func createOrg(name: String, orgType: String? = nil) async throws -> Org {
        struct Body: Encodable {
            let name: String
            let orgType: String?
            enum CodingKeys: String, CodingKey { case name; case orgType = "org_type" }
        }
        return try await request(path: "/orgs", method: "POST", body: Body(name: name, orgType: orgType),
                                 authorized: true, retryTransientFailures: false)
    }

    public func listMyOrgs() async throws -> [Org] { try await list("/orgs") }

    public func listOrgMembers(orgID: String) async throws -> [OrgMember] {
        try await list("/orgs/\(segment(orgID))/members")
    }

    public func removeOrgMember(orgID: String, userID: String) async throws {
        _ = try await request(path: "/orgs/\(segment(orgID))/members/\(segment(userID))", method: "DELETE",
                              body: nil as Empty?, authorized: true) as Empty
    }

    public func createOrgInvite(orgID: String, maxUses: Int? = nil, expiresInHours: Int? = nil) async throws -> Invite {
        try await postInvite(path: "/orgs/\(segment(orgID))/invites", role: OrgRole.teacher,
                             maxUses: maxUses, expiresInHours: expiresInHours)
    }

    public func listOrgInvites(orgID: String) async throws -> [Invite] {
        try await list("/orgs/\(segment(orgID))/invites")
    }

    // class

    public func createClass(orgID: String, name: String, grade: Int? = nil, subjectID: Int? = nil) async throws -> SchoolClass {
        struct Body: Encodable {
            let name: String
            let grade: Int?
            let subjectID: Int?
            enum CodingKeys: String, CodingKey { case name, grade; case subjectID = "subject_id" }
        }
        return try await request(path: "/orgs/\(segment(orgID))/classes", method: "POST",
                                 body: Body(name: name, grade: grade, subjectID: subjectID),
                                 authorized: true, retryTransientFailures: false)
    }

    public func listOrgClasses(orgID: String, includeArchived: Bool = false) async throws -> [SchoolClass] {
        try await list("/orgs/\(segment(orgID))/classes",
                       query: includeArchived ? [URLQueryItem(name: "include_archived", value: "true")] : [])
    }

    /// 我的班级（教师/学生视角，含 my_role）
    public func listMyClasses() async throws -> [SchoolClass] { try await list("/classes") }

    public func getClass(id: String) async throws -> SchoolClass { try await get("/classes/\(segment(id))") }

    /// 修改班级（目前仅用到 allow_mistake_detail 班级开关）
    public func updateClass(id: String, name: String? = nil, grade: Int? = nil,
                            allowMistakeDetail: Bool? = nil) async throws -> SchoolClass {
        struct Body: Encodable {
            let name: String?
            let grade: Int?
            let allowMistakeDetail: Bool?
            enum CodingKeys: String, CodingKey { case name, grade; case allowMistakeDetail = "allow_mistake_detail" }
        }
        return try await request(path: "/classes/\(segment(id))", method: "PATCH",
                                 body: Body(name: name, grade: grade, allowMistakeDetail: allowMistakeDetail),
                                 authorized: true)
    }

    public func archiveClass(id: String) async throws -> SchoolClass {
        try await request(path: "/classes/\(segment(id))", method: "DELETE", body: nil as Empty?, authorized: true)
    }

    public func listClassMembers(classID: String, role: String? = nil) async throws -> [OrgMember] {
        try await list("/classes/\(segment(classID))/members",
                       query: role.map { [URLQueryItem(name: "role", value: $0)] } ?? [])
    }

    public func removeClassMember(classID: String, userID: String) async throws {
        _ = try await request(path: "/classes/\(segment(classID))/members/\(segment(userID))", method: "DELETE",
                              body: nil as Empty?, authorized: true) as Empty
    }

    /// 退出班级（撤销统计共享；作业记录匿名化）
    public func leaveClass(id: String) async throws {
        _ = try await request(path: "/classes/\(segment(id))/leave", method: "POST",
                              body: nil as Empty?, authorized: true) as Empty
    }

    /// 学生设置是否向老师开放错题明细（仍需班级开关 allow_mistake_detail）
    public func setMistakeDetailConsent(classID: String, share: Bool) async throws -> OrgMember {
        struct Body: Encodable {
            let share: Bool
            enum CodingKeys: String, CodingKey { case share = "share_mistake_detail" }
        }
        return try await request(path: "/classes/\(segment(classID))/me/consent", method: "PUT",
                                 body: Body(share: share), authorized: true)
    }

    // invite

    public func createClassInvite(classID: String, role: String = OrgRole.student,
                                  maxUses: Int? = nil, expiresInHours: Int? = nil) async throws -> Invite {
        try await postInvite(path: "/classes/\(segment(classID))/invites", role: role,
                             maxUses: maxUses, expiresInHours: expiresInHours)
    }

    public func listClassInvites(classID: String) async throws -> [Invite] {
        try await list("/classes/\(segment(classID))/invites")
    }

    public func revokeInvite(id: String) async throws -> Invite {
        try await request(path: "/invites/\(segment(id))", method: "DELETE", body: nil as Empty?, authorized: true)
    }

    /// 预览邀请码（加入前展示班级/组织名与状态）
    public func previewInvite(code: String) async throws -> InvitePreview {
        try await get("/invites/\(segment(InviteCodeInput.normalize(code)))")
    }

    /// 凭邀请码加入；STUDENT 班级码必须 consent=true（调用方只在预览 requires_consent 时传值）
    public func joinInvite(code: String, consent: Bool?) async throws -> JoinResult {
        struct Body: Encodable {
            let code: String
            let consent: Bool?
        }
        return try await request(path: "/invites/join", method: "POST",
                                 body: Body(code: InviteCodeInput.normalize(code), consent: consent),
                                 authorized: true, retryTransientFailures: false)
    }

    private func postInvite(path: String, role: String, maxUses: Int?, expiresInHours: Int?) async throws -> Invite {
        struct Body: Encodable {
            let role: String
            let maxUses: Int?
            let expiresInHours: Int?
            enum CodingKeys: String, CodingKey {
                case role
                case maxUses = "max_uses"
                case expiresInHours = "expires_in_hours"
            }
        }
        return try await request(path: path, method: "POST",
                                 body: Body(role: role, maxUses: maxUses, expiresInHours: expiresInHours),
                                 authorized: true, retryTransientFailures: false)
    }

    // stats / assignments

    /// 班级聚合统计（恒聚合，aggregate_only=true）
    public func getClassStats(classID: String, days: Int? = nil, subjectID: Int? = nil, top: Int? = nil) async throws -> ClassStats {
        var query: [URLQueryItem] = []
        if let days { query.append(URLQueryItem(name: "days", value: String(days))) }
        if let subjectID, subjectID > 0 { query.append(URLQueryItem(name: "subject_id", value: String(subjectID))) }
        if let top { query.append(URLQueryItem(name: "top", value: String(top))) }
        return try await get("/classes/\(segment(classID))/stats", query: query)
    }

    public func createAssignment(classID: String, _ body: CreateAssignmentRequest) async throws -> Assignment {
        try await request(path: "/classes/\(segment(classID))/assignments", method: "POST",
                          body: body, authorized: true, retryTransientFailures: false)
    }

    public func listAssignments(classID: String) async throws -> [Assignment] {
        try await list("/classes/\(segment(classID))/assignments")
    }

    public func getAssignment(id: String) async throws -> Assignment { try await get("/assignments/\(segment(id))") }

    /// 对派发失败的学生重新派发
    public func redispatchAssignment(id: String) async throws -> Assignment {
        try await request(path: "/assignments/\(segment(id))/redispatch", method: "POST",
                          body: nil as Empty?, authorized: true, retryTransientFailures: false)
    }

    /// 教师撤回作业（撤回后不可再派发，学生端不再提醒）
    public func withdrawAssignment(id: String) async throws -> Assignment {
        try await request(path: "/assignments/\(segment(id))/withdraw", method: "POST",
                          body: nil as Empty?, authorized: true, retryTransientFailures: false)
    }

    /// 修改作业截止时间/提醒偏移（教师）；已撤回 409 ASSIGNMENT_WITHDRAWN
    public func updateAssignment(id: String, _ body: UpdateAssignmentRequest) async throws -> Assignment {
        try await request(path: "/assignments/\(segment(id))", method: "PATCH",
                          body: body, authorized: true, retryTransientFailures: false)
    }

    /// 一键催交：429 NUDGE_TOO_SOON 带 retry_after_s；已撤回/过期/班级归档为 409
    public func nudgeAssignment(id: String) async throws -> NudgeResult {
        try await request(path: "/assignments/\(segment(id))/nudge", method: "POST",
                          body: nil as Empty?, authorized: true, retryTransientFailures: false)
    }

    /// 我的作业（学生，含 practice_set_id/status/score）
    public func listMyAssignments() async throws -> [Assignment] { try await list("/me/assignments") }
}
