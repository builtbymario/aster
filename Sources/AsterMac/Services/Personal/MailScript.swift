import AsterKit
import Foundation

/// The AppleScript that Aster gives Mail. Every value from outside goes through `AppleScript.literal`.
enum MailScript {
    private static let headerRow = AppleScript.row("(item i of ids)", "my clean(item i of keys)", "my clean(item i of subjects)", "my clean(item i of senders)", "my stamp(item i of dates)", "(item i of states)")
    static let headerFields = 6

    /// The newest messages of each account's inbox. Both ends of the list are read, because the order
    /// depends on the kind of account; one request per property, not per message.
    static func newest(limit: Int) -> String {
        """
        set output to ""
        tell application "Mail"
            with timeout of 40 seconds
                repeat with owner in (every account whose enabled is true)
                    try
                        set box to first mailbox of owner whose name is "INBOX"
                        set total to count of messages of box
                        set ranges to {}
                        if total > \(limit * 2) then
                            set ranges to {{1, \(limit)}, {total - \(limit - 1), total}}
                        else if total > 0 then
                            set ranges to {{1, total}}
                        end if
                        repeat with r in ranges
                            set {ids, keys, subjects, senders, dates, states} to {id, message id, subject, sender, date received, read status} of (messages (item 1 of r) thru (item 2 of r) of box)
                            repeat with i from 1 to count of ids
                                set output to output & \(headerRow)
                            end repeat
                        end repeat
                    end try
                end repeat
            end timeout
        end tell
        return output
        """
    }
    static func search(_ text: String, in box: MailBox, days: Int, unread: Bool, limit: Int) -> String {
        let query = AppleScript.literal(text)
        var conditions = ["date received > earliest"]
        if box == .sent { conditions = ["date sent > earliest"] }
        if !text.isEmpty { conditions.append("(subject contains \(query) or sender contains \(query))") }
        if unread { conditions.append("read status is false") }
        return """
        set output to ""
        set earliest to (current date) - \(days) * days
        tell application "Mail"
            with timeout of 80 seconds
                repeat with box in \(boxes(box))
                    set found to (messages of box whose \(conditions.joined(separator: " and ")))
                    set total to count of found
                    if total > \(limit) then set total to \(limit)
                    repeat with i from 1 to total
                        set m to item i of found
                        set output to output & \(AppleScript.row("(id of m)", "my clean(message id of m)", "my clean(subject of m)", "my clean(sender of m)", "my stamp(date received of m)", "(read status of m)"))
                    end repeat
                end repeat
            end timeout
        end tell
        return output
        """
    }
    static let contentFields = 11
    static func read(_ id: MailID) -> String {
        """
        tell application "Mail"
            with timeout of 60 seconds
                \(find(id))
                set files to {}
                try
                    set files to name of every mail attachment of m
                end try
                return \(AppleScript.row("(id of m)", "my clean(message id of m)", "my clean(subject of m)", "my clean(sender of m)", "my stamp(date received of m)", "(read status of m)", "my joined(address of every to recipient of m)", "my joined(address of every cc recipient of m)", "my clean(reply to of m)", "my joined(files)", "my clean(content of m)"))
            end timeout
        end tell
        """
    }
    static func excerpts(_ ids: [MailID], length: Int) -> String {
        let parts = ids.map { id in
            """
                    try
                        \(find(id, indent: "                "))
                        set body to content of m
                        if (count of body) > \(length) then set body to text 1 thru \(length) of body
                        set output to output & \(AppleScript.row(AppleScript.literal(id.text), "my clean(body)"))
                    end try
            """
        }
        return """
        set output to ""
        tell application "Mail"
            with timeout of 40 seconds
        \(parts.joined(separator: "\n"))
            end timeout
        end tell
        return output
        """
    }

    static func compose(_ mail: OutgoingMail, finish: Finish) -> String {
        """
        tell application "Mail"
            with timeout of 60 seconds
                set draft to make new outgoing message with properties {subject:\(AppleScript.literal(mail.subject)), content:\(AppleScript.literal(mail.body + "\n")), visible:\(finish == .show)}
                tell draft
        \(recipients(mail))
                end tell
        \(attach(mail.attachments))
                \(finish.command)
            end timeout
        end tell
        """
    }
    enum Finish {
        case show, save, send
        var command: String {
            switch self {
            case .show: "activate"
            case .save: "save draft"
            // Mail answers false when it did not hand the message over.
            case .send: "if not (send draft) then error \"Mail did not send the message\" number \(MailScript.notSent)"
            }
        }
    }
    static let notSent = 7301

    static func reply(to id: MailID, body: String, all: Bool, attachments: [String]) -> String {
        """
        tell application "Mail"
            with timeout of 60 seconds
                \(find(id))
                set quoted to content of m
                set draft to reply m opening window true\(all ? " reply to all true" : "")
                delay 0.5
                set content of draft to \(AppleScript.literal(body + "\n\n")) & (sender of m) & ":" & linefeed & linefeed & quoted
        \(attach(attachments))
                activate
            end timeout
        end tell
        """
    }

    private static func recipients(_ mail: OutgoingMail) -> String {
        [("to", mail.to), ("cc", mail.cc), ("bcc", mail.bcc)].flatMap { kind, list in
            list.map { "            make new \(kind) recipient at end of \(kind) recipients with properties {address:\(AppleScript.literal($0))}" }
        }.joined(separator: "\n")
    }
    private static func attach(_ paths: [String]) -> String {
        guard !paths.isEmpty else { return "" }
        // Mail reads the files after the command returns: closing or sending at once would lose them.
        return paths.map { "        tell content of draft to make new attachment with properties {file name:(POSIX file \(AppleScript.literal($0)))} at after last paragraph" }.joined(separator: "\n") + "\n        delay 2"
    }
    private static func boxes(_ box: MailBox) -> String {
        switch box {
        case .inbox: "{inbox}"
        case .sent: "{sent mailbox}"
        case .named(let name): "my boxes(\(AppleScript.literal(name)))"
        }
    }
    private static func find(_ id: MailID, indent: String = "        ") -> String {
        guard case .named(let name) = id.box else { return "set m to first message of \(id.box == .sent ? "sent mailbox" : "inbox") whose id is \(id.number)" }
        return ["set m to missing value", "repeat with box in my boxes(\(AppleScript.literal(name)))", "    try", "        set m to first message of box whose id is \(id.number)", "    end try", "end repeat",
                "if m is missing value then error \"Message not found\" number -1728"].joined(separator: "\n" + indent)
    }
    /// Mailboxes with that name in every account and on this Mac.
    static let boxHandler = """
    on boxes(wanted)
        set found to {}
        tell application "Mail"
            repeat with owner in (every account whose enabled is true)
                try
                    set found to found & (every mailbox of owner whose name is wanted)
                end try
            end repeat
            try
                set found to found & (every mailbox whose name is wanted)
            end try
        end tell
        if found is {} then error "Mailbox not found" number -1728
        return found
    end boxes

    """

    static func headers(_ output: String, in box: MailBox) -> [MailHeader] {
        AppleScript.rows(output, fields: headerFields).compactMap { header($0, box) }
    }
    private static func header(_ row: [String], _ box: MailBox) -> MailHeader? {
        guard let number = Int(row[0]) else { return nil }
        return MailHeader(id: MailID(box: box, number: number), messageID: row[1], subject: row[2], sender: row[3], date: AppleScript.date(row[4]), read: row[5] == "true")
    }
    static func content(_ output: String, id: MailID) -> MailContent? {
        guard let row = AppleScript.rows(output, fields: contentFields).first, let header = header(row, id.box) else { return nil }
        return MailContent(header: header, to: row[6], cc: row[7], replyTo: row[8], body: row[10], attachments: row[9].isEmpty ? [] : row[9].components(separatedBy: ", "))
    }
}
