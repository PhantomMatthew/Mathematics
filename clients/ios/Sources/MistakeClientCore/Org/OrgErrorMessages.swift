import Foundation

/// 班级/教师端后端错误码 → 友好中文文案（openapi.yaml org 标签、services/org 错误码）。
public enum OrgErrorMessages {
    public enum Context: Sendable {
        case general
        /// 预览/加入邀请码：404 即邀请码不存在
        case invite
        /// 催交：429 即冷却期内
        case nudge
    }

    static let codeMessages: [String: String] = [
        "CONSENT_REQUIRED": "加入班级需要先同意向老师共享你的学习统计",
        "INVITE_NOT_FOUND": "邀请码不存在，请检查后重新输入",
        "INVITE_EXPIRED": "邀请码已过期，请向老师索取新的邀请码",
        "INVITE_REVOKED": "邀请码已被老师撤销",
        "INVITE_EXHAUSTED": "邀请码使用次数已用完，请联系老师",
        "ALREADY_MEMBER": "你已经在该班级/组织中了",
        "CLASS_ARCHIVED": "班级已归档，不能再加入或布置作业",
        "ORG_ARCHIVED": "该组织已归档，仅可查看，不能新建班级、邀请码或修改名称",
        "CLASS_FULL": "班级人数已满",
        "CLASS_LIMIT": "该组织的班级数已达上限",
        "ORG_LIMIT": "可创建的组织数已达上限",
        "LAST_ADMIN": "组织至少需要保留一名管理员",
        "NO_STUDENTS": "班级内还没有学生，无法布置作业",
        "FORBIDDEN": "你当前的角色没有权限执行该操作",
        "PERMISSION_DENIED": "你当前的角色没有权限执行该操作",
        "ASSIGNMENT_WITHDRAWN": "该作业已被撤回，不能再修改、催交或重新派发",
        "ASSIGNMENT_EXPIRED": "作业已过期超过 7 天，不能再催交",
        "NUDGE_TOO_SOON": "催交过于频繁，请稍后再试",
        "REJOIN_COOLDOWN": "退出班级后需等待一段时间才能重新加入",
        "MISTAKE_DETAIL_DISABLED": "该班级未开启错题明细查看",
        "MISTAKE_DETAIL_NOT_CONSENTED": "该学生未同意向老师开放错题内容",
        "NOT_FOUND": "内容不存在或你无权访问",
        "UNAVAILABLE": "班级服务暂不可用，请稍后重试",
        "INVALID_ARGUMENT": "提交的内容不合法，请检查后重试",
        "BAD_REQUEST": "提交的内容不合法，请检查后重试",
        "VALIDATION_FAILED": "提交的内容不合法，请检查后重试",
        "NO_SOURCE_MISTAKES": "该学生在此知识点下没有错题，无法出题",
        "QUOTA_EXCEEDED": "该学生今日生成额度已用完",
        "PRACTICE_ERROR": "练习集生成失败",
    ]

    public static func message(forCode code: String?) -> String? {
        code.flatMap { codeMessages[$0] }
    }

    public static func message(for error: Error, context: Context = .general) -> String {
        if let api = error as? APIClient.APIError {
            switch api {
            case .badRequest(let code, let serverMessage):
                let fallback = serverMessage.flatMap { $0.isEmpty ? nil : $0 } ?? "请求不合法，请检查后重试"
                return Self.message(forCode: code) ?? fallback
            case .conflict(let code):
                return Self.message(forCode: code) ?? "当前状态不允许该操作，请刷新后重试"
            case .rejoinCooldown(let seconds):
                return rejoinCooldownMessage(retryAfterSeconds: seconds)
            case .notFound:
                return context == .invite ? "邀请码不存在，请检查后重新输入" : "内容不存在，或你已不在该班级/组织中"
            case .unauthorized:
                return "登录已失效，请重新登录"
            case .quotaExceeded:
                return "额度已用完，请稍后再试"
            case .rateLimited(let seconds):
                return context == .nudge ? nudgeCooldownMessage(retryAfterSeconds: seconds) : "操作过于频繁，请稍后再试"
            case .serverError:
                return "服务暂时不可用，请稍后重试"
            case .transport:
                return "网络不可用，班级功能需要联网"
            case .decoding:
                return "数据解析失败，请稍后重试"
            default:
                break
            }
        }
        if error is CancellationError { return "已取消" }
        return error.localizedDescription
    }

    /// 「退出后需等待约 X 天才能重新加入」；剩余不足 1 天按小时，缺省秒数给通用文案
    public static func rejoinCooldownMessage(retryAfterSeconds: Int?) -> String {
        guard let seconds = retryAfterSeconds, seconds > 0 else {
            return "退出班级后需等待一段时间才能重新加入"
        }
        if seconds >= 86_400 {
            let days = (seconds + 86_399) / 86_400
            return "退出后需等待约 \(days) 天才能重新加入"
        }
        let hours = max(1, (seconds + 3_599) / 3_600)
        return "退出后需等待约 \(hours) 小时才能重新加入"
    }

    /// 派发失败原因（AssignmentStudent.failCode）
    public static func failCodeMessage(_ code: String?) -> String {
        message(forCode: code) ?? "派发失败"
    }
}
