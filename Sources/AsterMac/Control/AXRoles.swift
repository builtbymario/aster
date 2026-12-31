import AsterFlow

/// What to read of a control and what can be done with it, from its accessibility role.
enum AXRoles {
    static let core = AXAttributes(["AXRole", "AXSubrole", "AXTitle", "AXDescription", "AXIdentifier", "AXEnabled", "AXPosition", "AXSize", "AXChildren"])
    /// For what lives in a scroll area: a long table must not send thousands of rows.
    static let scrolled = AXAttributes(["AXRole", "AXSubrole", "AXTitle", "AXDescription", "AXIdentifier", "AXEnabled", "AXPosition", "AXSize",
                                        "AXVisibleRows", "AXVisibleChildren", "AXHeader"])
    static let geometry = AXAttributes(["AXPosition", "AXSize"])
    static let menu = AXAttributes(["AXRole", "AXTitle", "AXEnabled", "AXIdentifier", "AXMenuItemCmdChar", "AXMenuItemCmdModifiers", "AXMenuItemCmdVirtualKey",
                                    "AXMenuItemMarkChar", "AXChildren"])

    static func role(_ role: String, _ subrole: String) -> UIRole {
        switch role {
        case "AXWindow": subrole == "AXDialog" || subrole == "AXSystemDialog" ? .dialog : .window
        case "AXSheet", "AXDrawer": .sheet
        case "AXButton": subrole == "AXToggle" || subrole == "AXSwitch" ? .toggle : .button
        case "AXColorWell": .button
        case "AXCheckBox": subrole == "AXToggle" || subrole == "AXSwitch" ? .toggle : .checkbox
        case "AXSwitch", "AXToggle": .toggle
        case "AXRadioButton": subrole == "AXTabButton" ? .tab : .radio
        case "AXTabButton": .tab
        case "AXPopUpButton": .popUp
        case "AXMenuButton": .menuButton
        case "AXComboBox": .comboBox
        // An unreadable subrole counts as secure: see WindowTree.load.
        case "AXTextField", "AXDateTimeArea", "AXDateField", "AXTimeField":
            subrole == "AXSecureTextField" ? .secureField : subrole == "AXSearchField" ? .searchField : .textField
        case "AXSecureTextField": .secureField
        case "AXSearchField": .searchField
        case "AXTextArea": .textArea
        case "AXStaticText": .text
        case "AXHeading": .heading
        case "AXLink": .link
        case "AXImage": .image
        case "AXRow": .row
        case "AXCell": .cell
        case "AXList", "AXContentList", "AXDefinitionList": .list
        case "AXTable", "AXGrid": .table
        case "AXOutline", "AXBrowser": .outline
        case "AXSlider": .slider
        case "AXIncrementor": .stepper
        case "AXScrollArea": .scrollArea
        case "AXToolbar": .toolbar
        case "AXWebArea": .webArea
        case "AXDisclosureTriangle": .disclosure
        case "AXProgressIndicator", "AXBusyIndicator", "AXLevelIndicator", "AXRelevanceIndicator": .progress
        case "AXMenuBar": .menuBar
        case "AXMenuBarItem": .menuBarItem
        case "AXMenu": .menu
        case "AXMenuItem": .menuItem
        case "AXGroup", "AXSplitGroup", "AXTabGroup", "AXRadioGroup", "AXLayoutArea", "AXLayoutItem", "AXPopover": .group
        default: .other
        }
    }
    /// Decoration, or a second copy of what the rows already say.
    static let ignored: Set<String> = ["AXScrollBar", "AXValueIndicator", "AXSplitter", "AXGrowArea", "AXRuler", "AXRulerMarker", "AXMatte", "AXColumn", "AXHandle"]

    static func abilities(_ role: UIRole) -> UINode.Abilities {
        switch role {
        case .button, .link, .checkbox, .radio, .toggle, .tab, .disclosure, .image, .text, .heading, .cell: [.press, .showMenu]
        case .row: [.press, .showMenu, .focus]
        case .popUp: [.press, .showMenu, .setValue]
        case .menuButton, .menuBarItem, .menuItem: [.press, .showMenu]
        case .textField, .searchField, .comboBox: [.press, .setValue, .confirm, .focus, .showMenu]
        case .textArea: [.press, .setValue, .focus, .showMenu, .scroll]
        case .secureField: [.focus]
        case .slider, .stepper: [.setValue, .increment, .focus]
        case .scrollArea, .webArea, .list, .table, .outline: [.scroll, .showMenu]
        default: []
        }
    }

    // MARK: Second read, once the role is known. Secure fields never ask for AXValue.
    private static let naming = ["AXHelp", "AXTitleUIElement"]
    static let named = AXAttributes(naming)
    static let windowButton = AXAttributes(["AXRoleDescription", "AXHelp"])
    static let value = AXAttributes(["AXValue"])
    static let control = AXAttributes(["AXValue", "AXExpanded"] + naming)
    static let field = AXAttributes(["AXValue", "AXPlaceholderValue"] + naming)
    /// A document can be megabytes long: ask for its size first.
    static let area = AXAttributes(["AXNumberOfCharacters", "AXVisibleCharacterRange", "AXPlaceholderValue"] + naming)
    static let secure = AXAttributes(["AXPlaceholderValue"] + naming)
    static let row = AXAttributes(["AXSelected", "AXDisclosing", "AXExpanded"])
    static let page = AXAttributes(["AXURL"])
    static let window = AXAttributes(["AXDocument"])

    static func detail(_ role: UIRole, subrole: String, labelled: Bool) -> AXAttributes? {
        switch role {
        case .text, .progress: value
        case .textField, .searchField, .comboBox: field
        case .textArea: area
        case .secureField: secure
        case .checkbox, .radio, .toggle, .tab, .popUp, .slider, .stepper, .disclosure: control
        case .row, .cell: row
        case .webArea: page
        case .window, .dialog: window
        case .button where !labelled && !subrole.isEmpty: windowButton
        case .button, .menuButton, .link, .image: labelled ? nil : named
        default: nil
        }
    }
    /// Whether its children say something its own label does not.
    static func opens(_ role: UIRole, labelled: Bool) -> Bool {
        switch role {
        case .text, .secureField, .textField, .searchField, .textArea, .comboBox, .slider, .stepper, .progress, .menuItem, .menuBarItem, .menuBar, .popUp: false
        case .button, .link, .checkbox, .radio, .toggle, .tab, .menuButton, .image, .disclosure, .heading: !labelled
        default: true
        }
    }
    static func isText(_ role: UIRole) -> Bool { [.textField, .searchField, .textArea, .comboBox].contains(role) }
}
