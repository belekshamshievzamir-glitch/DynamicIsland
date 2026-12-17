import Foundation

/// Ответ в «Сообщения» (iMessage и SMS через iPhone) через AppleScript.
/// Чат ищем по имени из уведомления: сначала групповой чат с таким названием,
/// потом личный чат с этим контактом. macOS один раз спросит разрешение управлять «Сообщениями».
enum MessagesSender {
    enum Result { case sent, chatNotFound, failed(String) }

    static func send(_ text: String, to name: String, completion: @escaping (Result) -> Void) {
        let script = """
        set targetName to "\(escape(name))"
        set msg to "\(escape(text))"
        tell application "Messages"
            set target to missing value
            repeat with c in chats
                try
                    if name of c is targetName then
                        set target to c
                        exit repeat
                    end if
                end try
            end repeat
            if target is missing value then
                repeat with c in chats
                    try
                        set ps to participants of c
                        if (count of ps) is 1 then
                            set p to item 1 of ps
                            if (full name of p is targetName) or (name of p is targetName) or (handle of p is targetName) then
                                set target to c
                                exit repeat
                            end if
                        end if
                    end try
                end repeat
            end if
            if target is missing value then return "notfound"
            send msg to target
            return "ok"
        end tell
        """
        DispatchQueue.global(qos: .userInitiated).async {
            var error: NSDictionary?
            let out = NSAppleScript(source: script)?.executeAndReturnError(&error).stringValue
            let result: Result
            if let error { result = .failed(error[NSAppleScript.errorMessage] as? String ?? "AppleScript error") }
            else if out == "ok" { result = .sent }
            else { result = .chatNotFound }
            DispatchQueue.main.async { completion(result) }
        }
    }

    private static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }
}
