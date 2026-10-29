import Foundation

/// 作业推送深链解析（data 键均为字符串；按 type 与 route 路由）。纯逻辑，便于单测。
public enum PushRoute: Equatable, Sendable {
    /// 学生：assignment.assigned / due_soon → 练习集
    case practiceSet(UUID)
    /// 教师：assignment.due_summary → 班级内作业详情
    case classAssignment(classID: String, assignmentID: String)
    /// 目标缺失/无法解析时降级到班级列表
    case classes
    /// 非作业推送或无可用信息
    case home

    public static func parse(userInfo: [AnyHashable: Any]) -> PushRoute {
        var data: [String: String] = [:]
        for (k, v) in userInfo {
            guard let key = k as? String else { continue }
            if let s = v as? String { data[key] = s }
        }
        // 兼容 data 嵌套在 "data" 下的载荷
        if let nested = userInfo["data"] as? [String: Any] {
            for (k, v) in nested where data[k] == nil {
                if let s = v as? String { data[k] = s }
            }
        }
        return parse(data: data)
    }

    public static func parse(data: [String: String]) -> PushRoute {
        guard let type = data["type"], type.hasPrefix("assignment.") else { return .home }
        let route = data["route"] ?? ""
        switch type {
        case "assignment.assigned", "assignment.due_soon", "assignment.nudge":
            if let id = uuid(afterPrefix: "/practice/sets/", in: route) ?? data["practice_set_id"].flatMap(UUID.init) {
                return .practiceSet(id)
            }
            return data["class_id"] != nil ? .classes : .home
        case "assignment.due_summary":
            let parts = route.split(separator: "/").map(String.init)
            if parts.count == 4, parts[0] == "classes", parts[2] == "assignments" {
                return .classAssignment(classID: parts[1], assignmentID: parts[3])
            }
            if let c = data["class_id"], let a = data["assignment_id"], !c.isEmpty, !a.isEmpty {
                return .classAssignment(classID: c, assignmentID: a)
            }
            return .classes
        default:
            return .classes
        }
    }

    private static func uuid(afterPrefix prefix: String, in route: String) -> UUID? {
        guard route.hasPrefix(prefix) else { return nil }
        return UUID(uuidString: String(route.dropFirst(prefix.count)))
    }
}
