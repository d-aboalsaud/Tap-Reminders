import Foundation

/// Result of parsing a raw capture utterance/text.
struct ParsedCapture {
    var content: String
    var isUrgent: Bool
    var fireDate: Date?
    var savedPlace: SavedPlace?
    var triggerType: LocationTriggerType?
    var repeatRule: RepeatRule = .none
    var intervalMinutes: Int? = nil
    /// "5 minutes after I arrive at Work"
    var locationDelayMinutes: Int? = nil
    /// "set an alarm for 7am", "wake me up at 6"
    var wantsAlarm = false
    /// "when I get home", but no place called Home is saved on this iPhone.
    var missingPlace: MissingPlace? = nil

    struct MissingPlace {
        let name: String
        let trigger: LocationTriggerType
    }

    var hasCondition: Bool { fireDate != nil || savedPlace != nil || intervalMinutes != nil }

    /// Short sentence spoken back after voice capture.
    var spokenConfirmation: String {
        let placePhrase = savedPlace.map { place in
            let delay = locationDelayMinutes.map { $0 == 1 ? "1 minute after" : "\($0) minutes after" }
            return "\(delay ?? "when") you \(triggerType == .leave ? "leave" : "arrive at") \(place.name)"
        }
        let timePhrase = fireDate.map { date in
            let formatter = DateFormatter()
            formatter.dateStyle = Calendar.current.isDateInToday(date) ? .none : .medium
            formatter.timeStyle = .short
            return "at " + formatter.string(from: date)
        }
        if let minutes = intervalMinutes {
            let every = minutes == 60 ? "every hour"
                : minutes % 60 == 0 ? "every \(minutes / 60) hours"
                : "every \(minutes) minutes"
            return "I'll remind you \(every) during the day."
        }
        switch (timePhrase, placePhrase) {
        case let (time?, place?):
            return "I'll ping you for whichever comes first: \(time), or \(place)."
        case let (time?, nil):
            if repeatRule != .none, let date = fireDate {
                return "I'll remind you \(repeatRule.chipText(for: date).lowercased())."
            }
            return "I'll remind you \(time)."
        case let (nil, place?):
            return "I'll remind you \(place)."
        default:
            if let missingPlace { return "Saved, but \(missingPlace.name) isn't in your places yet." }
            return "Saved, but no time or place was set."
        }
    }
}

/// Rule-based parser. Captures a time, a location, or BOTH from one utterance —
/// when both are present the reminder is created directly in race mode.
enum CaptureParser {

    static func parse(_ rawText: String, savedPlaces: [SavedPlace], now: Date = .now) -> ParsedCapture {
        var text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        var urgent = false

        // Urgency: "!!" anywhere, or the word "urgent".
        if text.contains("!!") {
            urgent = true
            text = text.replacingOccurrences(of: "!!", with: "")
        }
        if let range = text.range(of: #"\burgent\b"#, options: [.regularExpression, .caseInsensitive]) {
            urgent = true
            text.removeSubrange(range)
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)

        // "remind me to buy milk" → content should be "buy milk".
        if let range = text.range(
            of: #"^\s*remind me( to| that)?\s+"#,
            options: [.regularExpression, .caseInsensitive]
        ) {
            text.removeSubrange(range)
        }

        // "call dad at 7 with an alarm", "… and make it an alarm", "gym at 7 alarm"
        let askedForAlarm = removeAlarmRequest(from: &text)

        // Only at the start, so "fix the alarm at 5pm" stays a normal reminder.
        let wantsAlarm = askedForAlarm || text.range(
            of: #"^((set|create|make|add|put)\s+)?((an|a|the|my|this)\s+)?alarm\b|^wake me\b"#,
            options: [.regularExpression, .caseInsensitive]
        ) != nil
        // "set an alarm for the gym" → "alarm for the gym"
        if let range = text.range(
            of: #"^(set|create|make|add|put)\s+((an|a|the|my|this)\s+)?(?=alarm\b)"#,
            options: [.regularExpression, .caseInsensitive]
        ) {
            text.removeSubrange(range)
        }

        // Interval ("every 2 hours", "every 30 minutes") — a distinct kind of
        // recurrence that fires all day; defaults to 9am–10pm, editable later.
        if let interval = matchInterval(in: text) {
            var content = text
            content.removeSubrange(interval.range)
            content = cleanContent(content)
            return ParsedCapture(
                content: content.isEmpty ? text : content,
                isUrgent: urgent,
                fireDate: nil,
                savedPlace: nil,
                triggerType: nil,
                repeatRule: .none,
                intervalMinutes: interval.minutes
            )
        }

        // Recurrence ("every day", "every monday", "daily") — detected before
        // the date so its phrase can be stripped and its weekday anchors the date.
        let repeatMatch = matchRepeat(in: text, now: now)

        let locationMatch = matchLocation(in: text, savedPlaces: savedPlaces)

        // Day of a monthly rule ("on the 15th"). Blanked out (same length, so
        // ranges still line up) before looking for a time, so the date detector
        // can't misread it.
        var monthDay = repeatMatch?.rule == .monthly ? matchMonthDay(in: text) : nil
        if let day = monthDay, let place = locationMatch?.2, day.range.overlaps(place) {
            monthDay = nil
        }
        // "5 minutes after" right before the place is a delay, not a clock time.
        let delay = locationMatch.flatMap { matchLocationDelay(in: text, before: $0.2) }
        var timeText = text
        for range in [monthDay?.range, delay?.range].compactMap({ $0 }) {
            let blank = String(repeating: " ", count: text.distance(from: range.lowerBound, to: range.upperBound))
            timeText.replaceSubrange(mapRange(range, from: text, to: timeText), with: blank)
        }
        let excluded = locationMatch.map { mapRange($0.2, from: text, to: timeText) }
        let dayComesFromRepeat = repeatMatch?.rule == .weekly || repeatMatch?.rule == .monthly
        let timeMatch = matchRelativeDuration(in: timeText, now: now, excluding: excluded).map { ($0.0, [$0.1]) }
            ?? matchBareHour(in: timeText, now: now, excluding: excluded, hasDay: dayComesFromRepeat)
            ?? matchDate(in: timeText, now: now, excluding: excluded).map { ($0.0, [$0.1]) }
        let timeRanges = (timeMatch?.1 ?? []).map { mapRange($0, from: timeText, to: text) }

        // Anchor the fire date: explicit time wins; a weekly rule shifts it to
        // its weekday; a rule with no time at all defaults to 9 AM.
        var fireDate = timeMatch?.0
        var repeatRule = RepeatRule.none
        if let repeatMatch {
            repeatRule = repeatMatch.rule
            fireDate = anchorDate(
                rule: repeatMatch.rule,
                weekday: repeatMatch.weekday,
                monthDay: monthDay?.day,
                time: fireDate,
                now: now
            )
        }

        // Strip condition phrases from the content. Ranges can overlap (the
        // date detector may swallow part of the repeat phrase), so merge them
        // as offsets first, then remove back-to-front.
        var content = text
        let offsets = ([locationMatch?.2, repeatMatch?.range, monthDay?.range, delay?.range].compactMap { $0 } + timeRanges)
            .map { (text.distance(from: text.startIndex, to: $0.lowerBound),
                    text.distance(from: text.startIndex, to: $0.upperBound)) }
            .sorted { $0.0 < $1.0 }
        var merged: [(Int, Int)] = []
        for range in offsets {
            if let last = merged.last, range.0 <= last.1 {
                merged[merged.count - 1].1 = max(last.1, range.1)
            } else {
                merged.append(range)
            }
        }
        for (start, end) in merged.reversed() {
            let si = content.index(content.startIndex, offsetBy: start)
            let ei = content.index(content.startIndex, offsetBy: end)
            content.removeSubrange(si..<ei)
        }
        content = cleanContent(content)
        // "remind me 5 minutes after I arrive at Work to check in" → "check in".
        if merged.first?.0 == 0, content.lowercased().hasPrefix("to ") {
            content = String(content.dropFirst(3)).trimmingCharacters(in: .whitespaces)
        }

        if wantsAlarm, content.lowercased() == "alarm for" { content = "alarm" }

        return ParsedCapture(
            content: content.isEmpty ? text : content,
            isUrgent: urgent,
            fireDate: fireDate,
            savedPlace: repeatRule == .none ? locationMatch?.0 : nil,
            triggerType: repeatRule == .none ? locationMatch?.1 : nil,
            repeatRule: repeatRule,
            locationDelayMinutes: repeatRule == .none && fireDate == nil ? delay?.minutes : nil,
            wantsAlarm: wantsAlarm,
            missingPlace: repeatRule == .none && locationMatch == nil ? matchMissingPlace(in: text) : nil
        )
    }

    // MARK: - Alarm wording

    /// Takes words that only ask for an alarm out of the reminder. An alarm that
    /// is the subject ("turn off the 6am alarm") must stay a normal reminder.
    private static func removeAlarmRequest(from text: inout String) -> Bool {
        let options: String.CompareOptions = [.regularExpression, .caseInsensitive]
        let refused = #"\b(don['’]?t|do not|never)\s+(make|set|put)\b|\b(without|not|no)\s+(as\s+)?(an\s+|the\s+)?alarm\b"#
        guard text.range(of: refused, options: options) == nil else { return false }

        let patterns = [
            // "make it an alarm"
            #"[\s,]*\b(and\s+|then\s+)?(please\s+)?(?!(set|put)\s+(this|that)\s+alarm)(make|set|put)\s+(it|this|that)\s+(as\s+|to\s+be\s+)?(an\s+)?alarm\b"#,
            // "with an alarm", but not "buy a clock with an alarm"
            #"(?<!\bclock)(?<!\bwatch)(?<!\bradio)(?<!\bphone)(?<!\bsystem)(?<!\bcar)(?:^|\s+)(with|as)\s+(an\s+)?alarm\b(?=[\s.,!]*$|,|\s+(at|on|in|to|for|when|every|next|today|tonight|tomorrow)\b)"#,
        ]
        for pattern in patterns {
            guard let range = text.range(of: pattern, options: options) else { continue }
            let isFirst = range.lowerBound == text.startIndex
            var rest = text.replacingCharacters(in: range, with: "")
                .trimmingCharacters(in: CharacterSet(charactersIn: " ,.!"))
            // "make it an alarm to call dad"
            if isFirst, let word = rest.range(of: #"^(to|for)\s+"#, options: options) { rest.removeSubrange(word) }
            // Nothing else was said: keep the words.
            if !rest.isEmpty { text = rest }
            return true
        }

        // "gym at 7 alarm", but not "cancel my 7am alarm"
        let aboutAnAlarm = #"^(turn|switch|cancel|delete|remove|stop|check|fix|change|silence)\b"#
        let afterTime = #"(?<!\bthe\s)(?<!\bmy\s)(?<!\ba\s)(?<!\ban\s)(?<!\bthis\s)(?<![\d:.])\d{1,2}([:.]\d{2})?\s*([ap]\.?m\.?|o['’]?clock)?\s+alarm[.!]*$"#
        if text.range(of: aboutAnAlarm, options: options) == nil,
           text.range(of: afterTime, options: options) != nil,
           let word = text.range(of: #"\s+alarm[.!]*$"#, options: options) {
            text.removeSubrange(word)
            return true
        }
        return false
    }

    // MARK: - Recurrence matching

    private static let weekdayNames = [
        "sunday": 1, "monday": 2, "tuesday": 3, "wednesday": 4,
        "thursday": 5, "friday": 6, "saturday": 7,
    ]

    /// "every 2 hours", "every 30 minutes", "every hour", "every half hour".
    private static func matchInterval(in text: String) -> (minutes: Int, range: Range<String.Index>)? {
        let lowered = text.lowercased()
        for (phrase, minutes) in [
            ("every half an hour", 30), ("every half hour", 30),
            ("every hour", 60), ("every minute", 1),
        ] {
            if let r = lowered.range(of: phrase) {
                return (minutes, mapRange(r, from: lowered, to: text))
            }
        }
        // "every N hours/minutes" with an explicit number.
        let pattern = #"every\s+("# + amountPattern + #")\s*(hours?|hrs?|h|minutes?|mins?|m)\b"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let full = Range(match.range, in: text),
              let numRange = Range(match.range(at: 1), in: text),
              let unitRange = Range(match.range(at: 2), in: text),
              let n = amount(text[numRange]), n >= 1
        else { return nil }
        let isHours = text[unitRange].lowercased().hasPrefix("h")
        return (isHours ? n * 60 : n, full)
    }

    private static func matchRepeat(
        in text: String,
        now: Date
    ) -> (rule: RepeatRule, weekday: Int?, range: Range<String.Index>)? {
        let lowered = text.lowercased()

        // "every monday", "every friday"…
        for (name, weekday) in weekdayNames {
            if let r = lowered.range(of: "every \(name)") {
                return (.weekly, weekday, mapRange(r, from: lowered, to: text))
            }
        }
        for (phrase, rule) in [
            ("every day", RepeatRule.daily), ("everyday", .daily), ("daily", .daily),
            ("every week", .weekly), ("weekly", .weekly),
            ("every month", .monthly), ("monthly", .monthly),
        ] {
            if let r = lowered.range(of: phrase) {
                return (rule, nil, mapRange(r, from: lowered, to: text))
            }
        }
        return nil
    }

    /// Day of the month in a monthly reminder: "on the 15th", "by the 1st",
    /// "on day 5", "the 1st of every month", "on the first".
    private static func matchMonthDay(in text: String) -> (day: Int, range: Range<String.Index>)? {
        let nth = #"(?:\d{1,2}(?:st|nd|rd|th)|first)"#
        let ofMonth = #"(?:\s+of\s+the\s+month|\s+of(?=\s+every\s+month))"#
        // What may follow the day, so "on the 2nd floor" or "on the first
        // monday" isn't read as a day of the month.
        let ending = #"(?=\s*$|\s*[,;.!](?:\s|$)|\s+(?:at|around|by|in|when|every|monthly|\d))"#
        let patterns = [
            #"\b(?:(?:on|by|around)\s+(?:the\s+)?|the\s+)"# + nth + ofMonth + "?" + ending,
            #"\b"# + nth + ofMonth + ending,
            #"\b(?:(?:on|by)\s+the|(?:on\s+)?(?:the\s+)?day)\s+\d{1,2}"# + ofMonth + "?" + ending,
            // "every month on the 1st pay rent"
            #"(?<=every month |monthly )on\s+(?:the\s+)?"# + nth + #"\b(?!\s+\w+day\b)"#,
        ]
        for pattern in patterns {
            guard let range = text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) else { continue }
            let day = Int(text[range].filter(\.isNumber)) ?? 1 // no digits: "first"
            if (1...31).contains(day) { return (day, range) }
        }
        return nil
    }

    /// Next time `day` comes round at the given time. Skips months too short to
    /// have it, because the reminder repeats on whatever day this date lands on.
    private static func nextMonthly(day: Int, hour: Int, minute: Int, after now: Date) -> Date? {
        let calendar = Calendar.current
        guard let thisMonth = calendar.dateInterval(of: .month, for: now)?.start else { return nil }
        for offset in 0...12 {
            guard let month = calendar.date(byAdding: .month, value: offset, to: thisMonth),
                  let days = calendar.range(of: .day, in: .month, for: month), days.contains(day),
                  let date = calendar.date(byAdding: .day, value: day - 1, to: month),
                  let fire = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: date)
            else { continue }
            if fire > now { return fire }
        }
        return nil
    }

    /// Next occurrence matching the rule: keeps the parsed time-of-day (or 9 AM),
    /// and moves to the requested weekday (weekly) or day of the month (monthly).
    private static func anchorDate(
        rule: RepeatRule, weekday: Int?, monthDay: Int?, time: Date?, now: Date
    ) -> Date {
        let calendar = Calendar.current
        var hour = 9, minute = 0
        if let time {
            hour = calendar.component(.hour, from: time)
            minute = calendar.component(.minute, from: time)
        }
        if let monthDay, let date = nextMonthly(day: monthDay, hour: hour, minute: minute, after: now) {
            return date
        }
        var components = DateComponents(hour: hour, minute: minute)
        if rule == .weekly {
            components.weekday = weekday ?? calendar.component(.weekday, from: time ?? now)
        }
        return calendar.nextDate(
            after: now, matching: components, matchingPolicy: .nextTime
        ) ?? now.addingTimeInterval(3600)
    }

    private static func mapRange(
        _ range: Range<String.Index>,
        from lowered: String,
        to original: String
    ) -> Range<String.Index> {
        let start = original.index(original.startIndex, offsetBy: lowered.distance(from: lowered.startIndex, to: range.lowerBound))
        let end = original.index(original.startIndex, offsetBy: lowered.distance(from: lowered.startIndex, to: range.upperBound))
        return start..<end
    }

    // MARK: - Location matching

    private static func matchLocation(
        in text: String,
        savedPlaces: [SavedPlace]
    ) -> (SavedPlace, LocationTriggerType, Range<String.Index>)? {
        matchPlaceName(in: text, names: savedPlaces.map(\.name)).map { (savedPlaces[$0.0], $0.1, $0.2) }
    }

    /// Everyday places people name without having saved them.
    private static let commonPlaces = [
        "Home", "House", "Work", "Office", "School", "University", "Gym", "Mosque",
    ]

    private static func matchMissingPlace(in text: String) -> ParsedCapture.MissingPlace? {
        matchPlaceName(in: text, names: commonPlaces).map {
            ParsedCapture.MissingPlace(name: commonPlaces[$0.0], trigger: $0.1)
        }
    }

    /// The place name with "when I get to", "when I leave"… before it. The first
    /// value is its position in `names`.
    private static func matchPlaceName(
        in text: String,
        names: [String]
    ) -> (Int, LocationTriggerType, Range<String.Index>)? {
        let lowered = text.lowercased()

        // If several saved-place names appear ("…my work at balsam"), take the one
        // mentioned last — the destination sits at the end of the condition clause.
        // Names only count as whole words ("gym" must not match "gymnastics").
        var bestMatch: (Int, Range<String.Index>)?
        for (place, rawName) in names.enumerated() {
            let name = rawName.lowercased()
            var searchEnd = lowered.endIndex
            while let r = lowered.range(of: name, options: .backwards, range: lowered.startIndex..<searchEnd) {
                if isWordBounded(r, in: lowered) {
                    // Same start → the longer name wins ("Home Office" over "Home").
                    if bestMatch == nil || r.lowerBound > bestMatch!.1.lowerBound
                        || (r.lowerBound == bestMatch!.1.lowerBound && r.upperBound > bestMatch!.1.upperBound) {
                        bestMatch = (place, r)
                    }
                    break
                }
                searchEnd = r.lowerBound
            }
        }
        guard let (place, nameRange) = bestMatch else { return nil }

        // A place mention only becomes a condition when a trigger phrase sits
        // close before it — otherwise "gym session at 7" would hijack the whole
        // sentence into a Gym reminder. Leave verbs win even when a generic
        // "at/in" sits between them and the name ("go out from my work at
        // Balsam" → leave), because arrive words like "at" are weak signals.
        let windowStart = lowered.index(
            nameRange.lowerBound, offsetBy: -60, limitedBy: lowered.startIndex
        ) ?? lowered.startIndex
        let window = windowStart..<nameRange.lowerBound
        let maxGap = 16 // chars allowed between phrase end and name ("my work at ")

        let trigger: LocationTriggerType
        let start: String.Index
        if let leaveRange = lastRange(ofAny: leavePhrases, in: lowered, within: window),
           lowered.distance(from: leaveRange.upperBound, to: nameRange.lowerBound) <= maxGap {
            trigger = .leave
            start = leaveRange.lowerBound
        } else if let arriveRange = lastRange(ofAny: arrivePhrases, in: lowered, within: window),
                  lowered.distance(from: arriveRange.upperBound, to: nameRange.lowerBound) <= maxGap {
            // "at 7am for gym": that "at" belongs to the time, not the place.
            let gap = lowered[arriveRange.upperBound..<nameRange.lowerBound]
            if gap.first(where: { $0 != " " })?.isNumber == true { return nil }
            trigger = .arrive
            start = arriveRange.lowerBound
        } else {
            return nil
        }

        // Map lowered-string indices back onto the original text (same length/positions).
        let origStart = text.index(text.startIndex, offsetBy: lowered.distance(from: lowered.startIndex, to: start))
        let origEnd = text.index(text.startIndex, offsetBy: lowered.distance(from: lowered.startIndex, to: nameRange.upperBound))
        return (place, trigger, origStart..<origEnd)
    }

    private static let numberWords = [
        "a": 1, "an": 1, "a couple of": 2, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6,
        "seven": 7, "eight": 8, "nine": 9, "ten": 10, "eleven": 11, "twelve": 12, "thirteen": 13,
        "fourteen": 14, "fifteen": 15, "sixteen": 16, "seventeen": 17, "eighteen": 18, "nineteen": 19,
        "twenty": 20, "thirty": 30, "forty": 40, "fifty": 50, "sixty": 60, "ninety": 90,
    ]

    /// Digits, or a number in words ("two", "forty-five"), before a unit.
    /// Voice capture often writes small numbers out.
    private static let amountPattern: String = {
        let words = numberWords.keys.sorted { $0.count > $1.count }.joined(separator: "|")
        return #"\d{1,4}(?=\s*[a-z])|(?:(?:twenty|thirty|forty|fifty)[\s-](?:one|two|three|four|five|six|seven|eight|nine)|"#
            + words + #")(?=\s)"#
    }()

    private static func amount(_ text: Substring) -> Int? {
        let lowered = text.lowercased()
        if let n = Int(lowered) ?? numberWords[lowered] { return n }
        let parts = lowered.split { $0 == "-" || $0.isWhitespace }.compactMap { numberWords[String($0)] }
        return parts.count == 2 ? parts[0] + parts[1] : nil
    }

    /// "5 minutes after I arrive at Work", "half an hour after leaving Home".
    /// Only counts when it runs straight into the place phrase.
    private static func matchLocationDelay(
        in text: String,
        before place: Range<String.Index>
    ) -> (minutes: Int, range: Range<String.Index>)? {
        let number = "half an|" + amountPattern
        let pattern = #"\b("# + number + #")\s*(minutes?|mins?|m|hours?|hrs?|h)\s+after\s+(?:i(?:['’]?m|\s+am)?\s+)?"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return nil }
        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range, in: text),
                  let amountRange = Range(match.range(at: 1), in: text),
                  let unitRange = Range(match.range(at: 2), in: text),
                  range.lowerBound < place.lowerBound, range.upperBound >= place.lowerBound
            else { continue }
            let isHours = text[unitRange].lowercased().hasPrefix("h")
            let minutes: Int
            if text[amountRange].lowercased() == "half an" {
                minutes = isHours ? 30 : 1
            } else if let n = amount(text[amountRange]), n > 0 {
                minutes = isHours ? n * 60 : n
            } else {
                continue
            }
            return (minutes, range)
        }
        return nil
    }

    private static func isWordBounded(_ range: Range<String.Index>, in text: String) -> Bool {
        if range.lowerBound > text.startIndex {
            let before = text[text.index(before: range.lowerBound)]
            if before.isLetter || before.isNumber { return false }
        }
        if range.upperBound < text.endIndex {
            let after = text[range.upperBound]
            if after.isLetter || after.isNumber { return false }
        }
        return true
    }

    /// Latest occurrence of any of the phrases inside the window (closest to the place name).
    private static func lastRange(
        ofAny phrases: [String],
        in text: String,
        within window: Range<String.Index>
    ) -> Range<String.Index>? {
        var best: Range<String.Index>?
        for phrase in phrases {
            if let r = text.range(of: phrase, options: .backwards, range: window) {
                // Latest match wins; on a tie at the same end, the longer phrase wins
                // ("when i go out from " over "out from ").
                if best == nil
                    || r.upperBound > best!.upperBound
                    || (r.upperBound == best!.upperBound && r.lowerBound < best!.lowerBound) {
                    best = r
                }
            }
        }
        return best
    }

    private static let leavePhrases = [
        "when i leave ", "when leaving ", "after i leave ", "before i leave ",
        "leaving ", "leave ",
        "when i go out from ", "when i go out of ", "go out from ", "go out of ",
        "when i get out of ", "get out of ", "when i exit ", "exit ", "out from ",
        "lama atla3 men ", "lamma atla3 men "
    ]
    private static let arrivePhrases = [
        "when i arrive at ", "when i get to ", "when i reach ", "when i get ",
        "arrive at ", "arriving at ", "get to ", "go to ", "get ", "reach ",
        "at ", "in ", "to ", "lama awsal ", "lamma awsal "
    ]

    // MARK: - Time matching

    /// "in 20 minutes", "after 2 hours", "in an hour", "in half an hour" —
    /// relative durations NSDataDetector can't handle.
    private static func matchRelativeDuration(
        in text: String,
        now: Date,
        excluding excludedRange: Range<String.Index>?
    ) -> (Date, Range<String.Index>)? {
        let pattern = #"\b(?:in|after)\s+(?:(half an)|("# + amountPattern + #")(\s+and\s+a\s+half)?)"#
            + #"\s*(minutes?|mins?|m|hours?|hrs?|h)\b(\s+and\s+a\s+half\b)?"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return nil }
        let nsRange = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: nsRange),
              let range = Range(match.range, in: text)
        else { return nil }
        if let excluded = excludedRange, range.overlaps(excluded) { return nil }

        func has(_ group: Int) -> Bool { match.range(at: group).location != NSNotFound }
        guard let unitRange = Range(match.range(at: 4), in: text) else { return nil }
        let isHours = text[unitRange].lowercased().hasPrefix("h")

        var quantity = 0.5 // "half an hour"
        if !has(1) {
            guard let amountRange = Range(match.range(at: 2), in: text), let n = amount(text[amountRange]) else {
                return nil
            }
            quantity = Double(n)
            // "1 and a half hours", "an hour and a half"
            if has(3) || has(5) { quantity += 0.5 }
        }

        let seconds = quantity * (isHours ? 3600 : 60)
        return (now.addingTimeInterval(seconds), range)
    }

    private static func namesWeekday(_ text: Substring) -> Bool {
        text.range(of: #"\b(sun|mon|tue|wed|thu|fri|sat)"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// "at 7", "at 7:30 tomorrow", "by 5 on Friday": an hour without am or pm.
    /// With no day it means the next 7 on the clock; 12 is noon unless it says
    /// night. On another day it means a waking hour: 7 to 11 in the morning, 12 to 6 in the afternoon.
    private static func matchBareHour(
        in text: String,
        now: Date,
        excluding excludedRange: Range<String.Index>?,
        hasDay: Bool
    ) -> (Date, [Range<String.Index>])? {
        // What may follow, so "look at 3 houses" isn't read as a time.
        let next = "on|today|tonight|tomorrow|every|everyday|daily|weekly|monthly|this|next|when|and|for|to|with"
            + "|monday|tuesday|wednesday|thursday|friday|saturday|sunday"
        let words = "one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve"
        let pattern = #"\b(?:at|by|around)\s+(\d{1,2}|"# + words + #")(?::([0-5]\d))?(?:\s*o['’]?clock)?"#
            + #"(\s+in\s+the\s+(?:morning|afternoon|evening)|\s+at\s+night)?"#
            + #"(?=\s*$|\s*[,;.!?](?:\s|$)|\s+(?:"# + next + #")\b)"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range, in: text),
              let hourRange = Range(match.range(at: 1), in: text),
              let spoken = amount(text[hourRange]), (1...23).contains(spoken)
        else { return nil }
        if let excludedRange, range.overlaps(excludedRange) { return nil }
        let minute = Range(match.range(at: 2), in: text).flatMap { Int(text[$0]) } ?? 0
        let calendar = Calendar.current

        // The day, looked for with the hour blanked out so ranges still line up.
        var dayText = text
        dayText.replaceSubrange(range, with: String(
            repeating: " ", count: text.distance(from: range.lowerBound, to: range.upperBound)
        ))
        var ranges = [range]
        var day: Date?
        var dayIsWeekday = false
        let today = #"\b(?:today|tonight|this\s+(?:morning|afternoon|evening))\b"#
        if let found = dayText.range(of: today, options: [.regularExpression, .caseInsensitive]) {
            ranges.append(mapRange(found, from: dayText, to: text))
        } else {
            let blankedExclusion = excludedRange.map { mapRange($0, from: text, to: dayText) }
            // From the start of today, so "Friday" said on a Friday can be today.
            let midnight = calendar.startOfDay(for: now)
            if let found = matchDate(in: dayText, now: midnight, excluding: blankedExclusion) {
                day = found.0
                dayIsWeekday = namesWeekday(dayText[found.1])
                ranges.append(mapRange(found.1, from: dayText, to: text))
            }
        }

        func says(_ words: String) -> Bool {
            text.range(of: #"\b(?:"# + words + #")\b"#, options: [.regularExpression, .caseInsensitive]) != nil
        }
        var hours: [Int]
        if spoken > 12 {
            hours = [spoken]
        } else if says("tonight|at night|tomorrow night") {
            // "tonight at 12" is midnight, "tonight at 1" is after it.
            hours = [spoken == 12 ? 0 : spoken <= 4 ? spoken : spoken + 12]
        } else if says("(?:this|in the|tomorrow) (?:afternoon|evening)") {
            hours = [spoken == 12 ? 12 : spoken + 12]
        } else if says("(?:this|in the|tomorrow) morning") {
            hours = [spoken == 12 ? 0 : spoken]
        } else if spoken == 12 {
            hours = [12] // noon, unless it says night
        } else if day != nil || hasDay {
            hours = [spoken < 7 ? spoken + 12 : spoken]
        } else {
            hours = [spoken % 12, spoken % 12 + 12]
        }

        if let day, let hour = hours.first,
           let date = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day) {
            if date > now { return (date, ranges) }
            if dayIsWeekday, let nextWeek = calendar.date(byAdding: .day, value: 7, to: date) {
                return (nextWeek, ranges)
            }
        }
        let soonest = hours.compactMap {
            calendar.nextDate(
                after: now, matching: DateComponents(hour: $0, minute: minute), matchingPolicy: .nextTime
            )
        }.min()
        return soonest.map { ($0, ranges) }
    }

    private static func matchDate(
        in text: String,
        now: Date,
        excluding excludedRange: Range<String.Index>? = nil
    ) -> (Date, Range<String.Index>)? {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue) else {
            return nil
        }
        let nsRange = NSRange(text.startIndex..., in: text)
        let matches = detector.matches(in: text, options: [], range: nsRange)

        for match in matches {
            guard var date = match.date, let range = Range(match.range, in: text) else { continue }
            // Skip anything inside the location phrase (e.g. a number in a place name).
            if let excluded = excludedRange, range.overlaps(excluded) { continue }
            // NSDataDetector can resolve bare times to earlier today; push to the next occurrence.
            if date <= now {
                let days = namesWeekday(text[range]) ? 7 : 1
                if let bumped = Calendar.current.date(byAdding: .day, value: days, to: date), bumped > now {
                    date = bumped
                } else {
                    continue
                }
            }
            // Include a leading "at/on/by/tomorrow" style connector in the removed range.
            var start = range.lowerBound
            let prefix = text[..<range.lowerBound].lowercased()
            for connector in ["at ", "on ", "by ", "around "] {
                if prefix.hasSuffixPhrase(connector) {
                    if let cRange = text.range(of: connector, options: [.backwards, .caseInsensitive], range: text.startIndex..<range.lowerBound) {
                        start = cRange.lowerBound
                    }
                    break
                }
            }
            return (date, start..<range.upperBound)
        }
        return nil
    }

    private static func cleanContent(_ raw: String) -> String {
        // A phrase removed from the middle leaves two spaces behind.
        var s = raw.replacingOccurrences(of: " {2,}", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // Strip dangling connectors left after removing the condition phrase.
        let danglers = ["at", "on", "by", "when", "when i", "to", "and", "or", ",", "every"]
        var changed = true
        while changed {
            changed = false
            for d in danglers {
                if s.lowercased().hasSuffix(" " + d) || s.lowercased() == d {
                    s = String(s.dropLast(d.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                    changed = true
                }
            }
        }
        return s.trimmingCharacters(in: CharacterSet(charactersIn: " ,."))
    }
}

private extension String {
    /// True if the string's trailing text (ignoring trailing spaces beyond one) ends with the phrase.
    func hasSuffixPhrase(_ phrase: String) -> Bool {
        lowercased().hasSuffix(phrase)
    }
}
