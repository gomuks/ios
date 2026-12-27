import GomuksKit
import SwiftUI

/// Asks for the arguments of a command or button before sending it.
struct CommandForm: View {
	let command: BotCommand
	let room: RoomStore
	let title: String
	let preview: ((CommandInvocation) -> String)?
	let onSubmit: (CommandInvocation) -> Void

	@State private var fields: [Field]
	@State private var members: [RoomMember] = []
	@FocusState private var focus: Focus?
	@Environment(Session.self) private var session
	@Environment(\.dismiss) private var dismiss

	private struct Field: Identifiable {
		let parameter: BotCommand.Parameter
		/// Parameters that aren't arrays always have exactly one value.
		var values: [String]
		var id: String { parameter.id }

		/// Returns nil if any of the values are invalid.
		var argument: JSONValue? {
			if case .array(let items) = parameter.schema {
				let parsed = values.filter { !$0.isEmpty }.map(items.parse)
				return parsed.contains(nil) ? nil : .array(parsed.compactMap(\.self))
			}
			let value = values.first ?? ""
			return value.isEmpty && parameter.isOptional ? .null : parameter.schema.parse(value)
		}
	}

	private struct Focus: Hashable {
		let key: String
		let index: Int
	}

	init(
		invocation: CommandInvocation, room: RoomStore, title: String, preview: ((CommandInvocation) -> String)? = nil,
		onSubmit: @escaping (CommandInvocation) -> Void
	) {
		command = invocation.command
		self.room = room
		self.title = title
		self.preview = preview
		self.onSubmit = onSubmit
		_fields = State(initialValue: invocation.command.parameters.map { parameter in
			let value = invocation.arguments[parameter.key] ?? parameter.defaultValue
			let values = parameter.isArray ? value.array?.map(\.argumentText) ?? [] : [value.argumentText]
			return Field(parameter: parameter, values: parameter.isArray && values.isEmpty ? [""] : values)
		})
	}

	private var invocation: CommandInvocation? {
		var arguments: [String: JSONValue] = [:]
		for field in fields {
			guard let argument = field.argument else {
				return nil
			}
			arguments[field.parameter.key] = argument
		}
		return CommandInvocation(command, arguments: arguments)
	}

	var body: some View {
		NavigationStack {
			Form {
				if !command.description.isEmpty {
					Text(command.description).foregroundStyle(.secondary).listRowBackground(Color.clear)
				}
				ForEach($fields) { $field in
					Section {
						fieldInput($field)
					} header: {
						Text(field.parameter.isOptional ? "\(field.parameter.key) (optional)" : field.parameter.key)
							.textCase(nil)
					} footer: {
						Text(field.parameter.description)
					}
				}
				if let preview {
					Section("Message") {
						Text(invocation.map(preview) ?? "Fill in the required fields first").foregroundStyle(.secondary)
					}
				}
			}
			.navigationTitle(title)
			.navigationBarTitleDisplayMode(.inline)
			.dialogKeys(cancel: { dismiss() })
			.toolbar {
				ToolbarItem(placement: .cancellationAction) {
					Button(role: .close) { dismiss() }
				}
				ToolbarItem(placement: .confirmationAction) {
					Button("Send", systemImage: "arrow.up") {
						if let invocation {
							dismiss()
							onSubmit(invocation)
						}
					}
					.disabled(invocation == nil)
				}
			}
		}
		.presentationDetents([.medium, .large])
		.task {
			if fields.contains(where: { $0.parameter.schema.allows(.userID) }) {
				try? await session.client.loadMembers(room)
				members = await room.members()
			}
		}
	}

	@ViewBuilder
	private func fieldInput(_ field: Binding<Field>) -> some View {
		let parameter = field.wrappedValue.parameter
		ForEach(field.wrappedValue.values.indices, id: \.self) { index in
			// The row can outlive the value for a moment when it's removed.
			let value = Binding {
				field.wrappedValue.values.indices.contains(index) ? field.wrappedValue.values[index] : ""
			} set: {
				field.wrappedValue.values[index] = $0
			}
			let schema = if case .array(let items) = parameter.schema { items } else { parameter.schema }
			HStack {
				input(parameter, schema, value)
					.focused($focus, equals: Focus(key: parameter.key, index: index))
				if parameter.isArray, field.wrappedValue.values.count > 1 {
					Button("Remove", systemImage: "minus.circle.fill", role: .destructive) {
						field.wrappedValue.values.remove(at: index)
					}
					.labelStyle(.iconOnly)
					.buttonStyle(.borderless)
				}
			}
			if schema.allows(.userID), focus == Focus(key: parameter.key, index: index) {
				memberSuggestions(value)
			}
		}
		if parameter.isArray {
			Button("Add", systemImage: "plus") { field.wrappedValue.values.append("") }
		}
	}

	@ViewBuilder
	private func input(
		_ parameter: BotCommand.Parameter, _ schema: BotCommand.Schema, _ value: Binding<String>
	) -> some View {
		switch schema {
		case .primitive(.boolean):
			Toggle(parameter.key, isOn: Binding { value.wrappedValue == "true" } set: { value.wrappedValue = String($0) })
		case .primitive(.integer):
			TextField(parameter.key, text: value).keyboardType(.numbersAndPunctuation)
		case .primitive(.string):
			TextField(parameter.key, text: value, axis: .vertical)
		case .literal(let literal):
			Text(literal.argumentText)
		case .union(let variants) where !variants.contains(where: { if case .primitive = $0 { true } else { false } }):
			Picker(parameter.key, selection: value) {
				if parameter.isOptional || parameter.isArray {
					Text("None").tag("")
				}
				ForEach(variants.map(\.defaultValue.argumentText), id: \.self) { Text($0).tag($0) }
			}
		default:
			TextField(parameter.key, text: value)
				.textInputAutocapitalization(.never)
				.autocorrectionDisabled()
		}
	}

	@ViewBuilder
	private func memberSuggestions(_ value: Binding<String>) -> some View {
		let matches = members.matching(value.wrappedValue).prefix(4)
		if !matches.contains(where: { $0.userID == value.wrappedValue }) {
			ForEach(matches) { member in
				Button { value.wrappedValue = member.userID } label: {
					HStack {
						AvatarView(userID: member.userID, profile: member.profile, size: 28)
						VStack(alignment: .leading) {
							Text(member.displayName)
							Text(member.userID).font(.caption).foregroundStyle(.secondary)
						}
						.lineLimit(1)
					}
				}
				.buttonStyle(.plain)
			}
		}
	}
}
