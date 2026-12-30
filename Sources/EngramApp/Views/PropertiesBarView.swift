import SwiftUI
import EngramCore

struct PropertiesBarView: View {
    let properties: [NoteProperty]
    let isReadOnly: Bool
    @Binding var isAddingProperty: Bool
    let theme: EngramTheme
    let onSetProperty: (String, String) -> Void
    let onAddProperty: (String, String) -> Void
    let onRemoveProperty: (String) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var userExpandedOverride: Bool? = nil
    #else
    @State private var isExpanded: Bool = true
    #endif
    @State private var isHeaderHovered: Bool = false
    @State private var newKey: String = ""
    @State private var newValue: String = ""
    @FocusState private var addFieldFocus: AddFieldFocus?

    #if os(iOS)
    private var isExpanded: Bool {
        userExpandedOverride ?? (horizontalSizeClass != .compact)
    }

    private func setExpanded(_ expanded: Bool) {
        userExpandedOverride = expanded
    }
    #else
    private func setExpanded(_ expanded: Bool) {
        isExpanded = expanded
    }
    #endif

    private enum AddFieldFocus: Hashable {
        case key
        case value
    }

    init(
        properties: [NoteProperty],
        isReadOnly: Bool,
        isAddingProperty: Binding<Bool>,
        theme: EngramTheme,
        onSetProperty: @escaping (String, String) -> Void,
        onAddProperty: @escaping (String, String) -> Void,
        onRemoveProperty: @escaping (String) -> Void
    ) {
        self.properties = properties
        self.isReadOnly = isReadOnly
        self._isAddingProperty = isAddingProperty
        self.theme = theme
        self.onSetProperty = onSetProperty
        self.onAddProperty = onAddProperty
        self.onRemoveProperty = onRemoveProperty
    }

    var body: some View {
        if properties.isEmpty && (!isAddingProperty || isReadOnly) {
            EmptyView()
        } else {
            VStack(alignment: .leading, spacing: 0) {
                headerRow

                if isExpanded {
                    #if os(iOS)
                    if horizontalSizeClass == .compact {
                        ViewThatFits(in: .vertical) {
                            propertyRowsContent
                            ScrollViewReader { proxy in
                                ScrollView {
                                    propertyRowsContent
                                }
                                .frame(height: 160)
                                .onAppear {
                                    if isAddingProperty {
                                        proxy.scrollTo("add-property-row", anchor: .bottom)
                                    }
                                }
                                .onChange(of: isAddingProperty) { _, adding in
                                    if adding {
                                        proxy.scrollTo("add-property-row", anchor: .bottom)
                                    }
                                }
                            }
                        }
                        .frame(maxHeight: 160)
                    } else {
                        propertyRowsContent
                    }
                    #else
                    propertyRowsContent
                    #endif
                }

                Rectangle()
                    .fill(theme.hairlineColor)
                    .frame(height: 0.5)
            }
            .background(theme.editorBgColor)
            .onChange(of: isAddingProperty) { _, adding in
                if adding && !isReadOnly {
                    if !isExpanded {
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) {
                            setExpanded(true)
                        }
                    }
                    newKey = ""
                    newValue = ""
                    addFieldFocus = .key
                } else {
                    addFieldFocus = nil
                }
            }
            .onAppear {
                if isAddingProperty && !isReadOnly {
                    setExpanded(true)
                    addFieldFocus = .key
                }
            }
        }
    }

    private var propertyRowsContent: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(properties) { property in
                PropertyBarRow(
                    property: property,
                    isReadOnly: isReadOnly,
                    theme: theme,
                    onSetProperty: onSetProperty,
                    onRemoveProperty: onRemoveProperty
                )
            }

            if isAddingProperty && !isReadOnly {
                addPropertyRow
                    .id("add-property-row")
            }
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 8)
    }

    private var headerRow: some View {
        HStack(spacing: 6) {
            Button {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) {
                    setExpanded(!isExpanded)
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(theme.dimTextColor.opacity(0.65))
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .frame(width: 10, height: 10)

                    Text(!isExpanded && !properties.isEmpty ? "Properties (\(properties.count))" : "Properties")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(theme.dimTextColor)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Properties")
            .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")

            Spacer()

            if !isReadOnly && !isAddingProperty {
                #if os(iOS)
                let showAddButton = true
                let addButtonSize: CGFloat = 26
                #else
                let showAddButton = isHeaderHovered
                let addButtonSize: CGFloat = 18
                #endif

                Button {
                    isAddingProperty = true
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(theme.dimTextColor)
                        .frame(width: addButtonSize, height: addButtonSize)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .opacity(showAddButton ? 0.8 : 0)
                .allowsHitTesting(showAddButton)
                .help("Add Property")
                .accessibilityLabel("Add Property")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .onHover { isHeaderHovered = $0 }
    }

    private var addPropertyRow: some View {
        HStack(alignment: .center, spacing: 10) {
            TextField("Key", text: $newKey)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .foregroundStyle(theme.textColor)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
                .focused($addFieldFocus, equals: .key)
                .frame(width: 110, alignment: .leading)
                .onSubmit {
                    let trimmedKey = newKey.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmedKey.isEmpty else {
                        cancelAddProperty()
                        return
                    }
                    if newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        addFieldFocus = .value
                    } else {
                        commitAddProperty()
                    }
                }
                .accessibilityLabel("Property key")

            TextField("Value", text: $newValue)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .foregroundStyle(theme.textColor)
                .focused($addFieldFocus, equals: .value)
                .frame(maxWidth: .infinity, alignment: .leading)
                .onSubmit {
                    commitAddProperty()
                }
                .accessibilityLabel("Property value")

            Button {
                cancelAddProperty()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(theme.dimTextColor.opacity(0.75))
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Cancel")
            .accessibilityLabel("Cancel adding property")
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 4)
                .fill(theme.codeBgColor.opacity(0.6))
        )
        .onKeyPress(.escape) {
            cancelAddProperty()
            return .handled
        }
    }

    private func commitAddProperty() {
        let trimmedKey = newKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedValue = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            cancelAddProperty()
            return
        }
        newKey = ""
        newValue = ""
        isAddingProperty = false
        onAddProperty(trimmedKey, trimmedValue)
    }

    private func cancelAddProperty() {
        newKey = ""
        newValue = ""
        isAddingProperty = false
    }
}

private struct PropertyBarRow: View {
    let property: NoteProperty
    let isReadOnly: Bool
    let theme: EngramTheme
    let onSetProperty: (String, String) -> Void
    let onRemoveProperty: (String) -> Void

    @State private var isHovered: Bool = false
    @State private var draftText: String
    @State private var lastCommittedValue: String? = nil
    @FocusState private var isFieldFocused: Bool

    init(
        property: NoteProperty,
        isReadOnly: Bool,
        theme: EngramTheme,
        onSetProperty: @escaping (String, String) -> Void,
        onRemoveProperty: @escaping (String) -> Void
    ) {
        self.property = property
        self.isReadOnly = isReadOnly
        self.theme = theme
        self.onSetProperty = onSetProperty
        self.onRemoveProperty = onRemoveProperty
        self._draftText = State(initialValue: Self.displayText(for: property))
    }

    var body: some View {
        HStack(alignment: property.valueType == .raw ? .top : .center, spacing: 10) {
            Text(property.key)
                .font(.system(size: 12))
                .foregroundStyle(theme.dimTextColor)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(width: 110, alignment: .leading)

            valueEditor
                .frame(maxWidth: .infinity, alignment: .leading)

            if !isReadOnly && !property.key.isEmpty {
                #if os(iOS)
                let showRemoveButton = true
                let removeButtonSize: CGFloat = 24
                #else
                let showRemoveButton = isHovered
                let removeButtonSize: CGFloat = 18
                #endif

                Button {
                    onRemoveProperty(property.key)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(theme.dimTextColor)
                        .frame(width: removeButtonSize, height: removeButtonSize)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .opacity(showRemoveButton ? 0.75 : 0)
                .allowsHitTesting(showRemoveButton)
                .help("Remove \(property.key)")
                .accessibilityLabel("Remove \(property.key)")
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(
            RoundedRectangle(cornerRadius: 4)
                .fill(isHovered ? theme.selectionBgColor.opacity(0.35) : Color.clear)
        )
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .onChange(of: property) { _, updated in
            lastCommittedValue = nil
            let next = Self.displayText(for: updated)
            if draftText != next {
                draftText = next
            }
        }
        .modifier(
            ConditionalRemoveAccessibilityAction(
                isEnabled: !isReadOnly && !property.key.isEmpty,
                key: property.key,
                onRemove: { onRemoveProperty(property.key) }
            )
        )
    }

    @ViewBuilder
    private var valueEditor: some View {
        switch property.valueType {
        case .checkbox:
            #if os(macOS)
            Toggle(
                "",
                isOn: Binding(
                    get: { property.valueText.lowercased() == "true" },
                    set: { next in
                        guard !isReadOnly else { return }
                        onSetProperty(property.key, next ? "true" : "false")
                    }
                )
            )
            .labelsHidden()
            .toggleStyle(.checkbox)
            .controlSize(.small)
            .disabled(isReadOnly)
            .accessibilityLabel(property.key)
            #else
            let checked = property.valueText.lowercased() == "true"
            Button {
                guard !isReadOnly else { return }
                onSetProperty(property.key, checked ? "false" : "true")
            } label: {
                Image(systemName: checked ? "checkmark.square.fill" : "square")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(checked ? theme.accentColor : theme.dimTextColor)
            }
            .buttonStyle(.plain)
            .disabled(isReadOnly)
            .accessibilityLabel(property.key)
            .accessibilityValue(checked ? "Checked" : "Unchecked")
            #endif

        case .date:
            TextField("YYYY-MM-DD", text: $draftText)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5).monospacedDigit())
                .foregroundStyle(theme.textColor)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
                .focused($isFieldFocused)
                .disabled(isReadOnly)
                .onSubmit { commitScalar() }
                .onChange(of: isFieldFocused) { _, focused in
                    if !focused { commitScalar() }
                }
                .accessibilityLabel(property.key)

        case .list, .tags:
            TextField("", text: $draftText)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .foregroundStyle(theme.textColor)
                .focused($isFieldFocused)
                .disabled(isReadOnly)
                .onSubmit { commitList() }
                .onChange(of: isFieldFocused) { _, focused in
                    if !focused { commitList() }
                }
                .accessibilityLabel(property.key)

        case .number:
            TextField("", text: $draftText)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5).monospacedDigit())
                .foregroundStyle(theme.textColor)
                .focused($isFieldFocused)
                .disabled(isReadOnly)
                .onSubmit { commitScalar() }
                .onChange(of: isFieldFocused) { _, focused in
                    if !focused { commitScalar() }
                }
                .accessibilityLabel(property.key)

        case .text:
            TextField("", text: $draftText)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .foregroundStyle(theme.textColor)
                .focused($isFieldFocused)
                .disabled(isReadOnly)
                .onSubmit { commitScalar() }
                .onChange(of: isFieldFocused) { _, focused in
                    if !focused { commitScalar() }
                }
                .accessibilityLabel(property.key)

        case .raw:
            Text(property.valueText)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(theme.dimTextColor)
                .lineLimit(3)
                .textSelection(.enabled)
                .accessibilityLabel(property.key.isEmpty ? "Raw property" : property.key)
        }
    }

    private func commitScalar() {
        guard !isReadOnly else { return }
        let cleaned = draftText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned != property.valueText && cleaned != lastCommittedValue else { return }
        lastCommittedValue = cleaned
        onSetProperty(property.key, cleaned)
    }

    private func commitList() {
        guard !isReadOnly else { return }
        let isTagList = property.valueType == .tags
        let parsedItems: [String] = draftText
            .split(separator: ",", omittingEmptySubsequences: false)
            .map { raw -> String in
                var item = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if isTagList && item.hasPrefix("#") {
                    item = String(item.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
                }
                return item
            }
            .filter { !$0.isEmpty }

        guard parsedItems != property.listValues else { return }
        let formatted = "[\(parsedItems.map(Self.formatYAMLInlineItem).joined(separator: ", "))]"
        guard formatted != lastCommittedValue else { return }
        lastCommittedValue = formatted
        onSetProperty(property.key, formatted)
    }

    private static func displayText(for property: NoteProperty) -> String {
        switch property.valueType {
        case .list, .tags:
            return property.listValues.isEmpty ? property.valueText : property.listValues.joined(separator: ", ")
        default:
            return property.valueText
        }
    }

    private static func formatYAMLInlineItem(_ item: String) -> String {
        let needsQuotes = item.contains(",")
            || item.contains("[")
            || item.contains("]")
            || item.contains("{")
            || item.contains("}")
            || item.contains(":")
            || item.contains("#")
            || item.contains("\"")
            || item.contains("'")
        guard needsQuotes else { return item }
        let escaped = item
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }
}

private struct ConditionalRemoveAccessibilityAction: ViewModifier {
    let isEnabled: Bool
    let key: String
    let onRemove: () -> Void

    func body(content: Content) -> some View {
        if isEnabled {
            content.accessibilityAction(named: Text("Remove \(key)"), onRemove)
        } else {
            content
        }
    }
}
