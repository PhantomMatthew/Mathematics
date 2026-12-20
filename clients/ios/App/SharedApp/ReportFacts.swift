import SwiftUI
import ExercitareClientCore

struct ReportFacts: View {
  let value: JSONValue
  var body: some View {
    switch value {
    case .object(let values):
      ForEach(values.keys.sorted().filter { !["answer","images","steps","raw_answer"].contains($0) }, id: \.self) { key in
        if case .object = values[key]! {
          DisclosureGroup(key) { ReportFacts(value: values[key]!) }
        } else if case .array = values[key]! {
          DisclosureGroup(key) { ReportFacts(value: values[key]!) }
        } else {
          Text("\(key): \(values[key]!.stringValue ?? values[key]!.pretty)")
        }
      }
    case .array(let rows):
      ForEach(Array(rows.enumerated()), id: \.offset) { _, item in ReportFacts(value: item) }
    case .null: EmptyView()
    default: Text(value.stringValue ?? value.pretty)
    }
  }
}
