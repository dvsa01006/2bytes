import Foundation

/// Lets a receiver that runs from the second area start another program from the first one.
/// Its own program, the loader and the settings are never erased or written, so the way back
/// is to clear 32 bytes. `ReceiverBase` tells what must stay.
struct ReceiverSwitch {
    enum Stage: String, CaseIterable {
        /// Writes the new program beside the running one.
        case add
        /// Clears the header of the new program. Works whichever program is running.
        case undo
        /// `undo` for a program that may leave this USB mode soon after it starts: few requests, then the write.
        case quickUndo = "quick-undo"
        /// Makes the first area equal to the copy again.
        case restore
        /// Makes room in the first area, see `ReceiverMove`.
        case move
    }

    enum Failure: LocalizedError, Equatable {
        case copy, otherDevice(Int), running, single, stopped, spread(Int), mismatch(Int), cleared, unsure, missed, wide

        var errorDescription: String? {
            switch self {
            case .copy: return t("Копия не подходит: в ней должна работать вторая область.", "This copy does not fit: its second area must be the running one.")
            case .otherDevice(let address): return String(format: t("Память донгла отличается от ожидаемой: 0x%05X.", "The dongle's memory is not as expected: 0x%05X."), address)
            case .running: return t("Сейчас работает новая прошивка. Сначала верните донгл и вставьте его заново.", "The new firmware is running. Restore the dongle and plug it in again first.")
            case .single: return t("На донгле только одна прошивка, вернуться не к чему.", "The dongle holds one firmware only, there is nothing to go back to.")
            case .stopped: return t("Новая прошивка уже отключена. Выньте донгл и вставьте его снова.", "The new firmware is already off. Unplug the dongle and plug it in again.")
            case .spread(let address): return String(format: t("Изменилась память, которую менять нельзя: 0x%05X.", "Memory that must stay has changed: 0x%05X."), address)
            case .mismatch(let address): return String(format: t("Записанное не совпало: 0x%05X.", "The written data does not match: 0x%05X."), address)
            case .cleared: return t("Новая прошивка записалась с ошибкой, поэтому программа сразу её отключила.", "The new firmware was written with an error, so the app turned it off at once.")
            case .wide: return t("Память этого донгла устроена иначе, программа его не поддерживает.", "The memory of this dongle works differently. The app does not support it.")
            case .missed: return t("Не удалось поймать донгл сразу после подключения.", "The dongle could not be caught right after it was plugged in.")
            case .unsure: return t("Запись прервалась в самом конце. Неизвестно, целая ли новая прошивка.", "Writing stopped at the very end. It is unknown whether the new firmware is complete.")
            }
        }
    }

    /// `willWrite` comes once, right before the first change.
    /// During `waiting` the receiver may be unplugged.
    enum Event: Equatable { case step(String), progress(Double), waiting(String), willWrite }

    struct State: Equatable {
        /// The area whose program is running.
        let running: ReceiverFlash.Area
        /// The new program is complete in the first area.
        let added: Bool
        /// The first area equals the copy. Without a copy: nothing in it can start.
        let original: Bool
        /// A full copy of this receiver is there.
        var copied = true
        /// The program in the second area runs and is already the wanted one.
        var suits = false
    }

    static let area = Int(WritePermit.firstArea.lowerBound)..<Int(WritePermit.firstArea.upperBound)

    let base: ReceiverBase, new: ReceiverImage
    /// The whole memory, if there is a copy.
    let copy: [UInt8]?
    let session: GipSession
    private let permit: WritePermit

    init(copy: [UInt8], new: ReceiverImage, session: GipSession, permit: WritePermit) throws {
        self.init(base: try ReceiverBase(copy: copy, program: ReceiverImage(copy: copy)), copy: copy, new: new, session: session, permit: permit)
    }

    init(base: ReceiverBase, copy: [UInt8]? = nil, new: ReceiverImage, session: GipSession, permit: WritePermit) {
        self.base = base; self.copy = copy; self.new = new; self.session = session
        self.permit = permit.limited(to: WritePermit.firstArea)
    }

    /// Reads only. Throws if what must stay is not as in `base`.
    func state() throws -> State {
        let running = try update.inspect()
        if running == .first, try retired() { throw Failure.stopped }
        let added = try mismatch(new.program, at: Self.area.lowerBound) == nil
        guard running == .second || added else { throw ReceiverUpdate.Failure.unknownProgram }
        if let address = try changed(base.kept) { throw Failure.otherDevice(address) }
        return try State(running: running, added: added, original: copy.map { try mismatch(Array($0[Self.area]), at: Self.area.lowerBound) == nil } ?? retired(),
                         copied: copy != nil, suits: running == .second && mismatch(new.program, at: Self.area.upperBound) == nil)
    }

    /// Reconnect the receiver after `add` and `undo`.
    func run(_ stage: Stage, report: (Event) -> Void = { _ in }) throws {
        func log(_ text: String) { report(.step(text)) }
        guard stage != .quickUndo, stage != .move else { throw Failure.copy }
        log(t("Сверяю память донгла", "Comparing the dongle's memory"))
        switch stage {
        case .add:
            let before = try state()
            guard before.running == .second else { throw Failure.running }
            if before.added { return log(t("Менять нечего: новая прошивка уже записана", "Nothing to change: the new firmware is already written")) }
            log(t("Записываю новую прошивку рядом с рабочей. Это займёт около пяти минут", "Writing the new firmware beside the running one. This takes about five minutes"))
            report(.willWrite)
            // From the header page on, a replug could start a program that is not proven complete.
            var header = false
            try prepare()
            do {
                // Only the 256-byte erase has been tried on a receiver.
                try GipRegionWriter(session: session, permit: permit).write(new.program, at: UInt32(Self.area.lowerBound), largeErase: false, progress: { report(.progress($0)) }) { step in
                    if step == .firstErase { // The loader lies right below. One request must erase one page.
                        if let address = try changed(base.kept.filter { $0.start >= ReceiverFlash.loaderBase && $0.start < Self.area.lowerBound }) { throw Failure.spread(address) }
                        return
                    }
                    log(step == .erased ? t("Место очищено, проверяю остальную память", "The space is clear, checking the other memory") : t("Записано всё, кроме заголовка. Проверяю", "Everything but the header is written. Verifying"))
                    try intact(); if step == .allButFirstPage { try matches(Array(new.program[0x100...]), at: Self.area.lowerBound + 0x100) }
                    header = step == .allButFirstPage
                }
                try intact(); try matches(new.program, at: Self.area.lowerBound)
            } catch where header {
                // If the kept memory changed, the new program may be the only good one: leave it.
                if case .spread = error as? Failure { throw error }
                guard (try? clear()) != nil else { throw Failure.unsure }
                throw Failure.cleared
            }
        case .undo:
            // Must work even if something else is damaged: only the way back itself has to be intact.
            let running = try update.inspect()
            if let address = try changed(base.way) { throw Failure.otherDevice(address) }
            if try retired() {
                if running == .first { throw Failure.stopped }
                return log(t("Менять нечего: новая прошивка уже отключена", "Nothing to change: the new firmware is already off"))
            }
            log(t("Отключаю новую прошивку", "Turning the new firmware off"))
            report(.willWrite)
            try clear()
            if let address = try changed(base.way) { throw Failure.spread(address) }
        case .quickUndo, .move: break // Handled above, and by `ReceiverMove`.
        case .restore:
            guard let copy else { throw Failure.copy }
            let before = try state()
            guard before.running == .second else { throw Failure.running }
            if before.original { return log(t("Менять нечего: память совпадает с копией", "Nothing to change: the memory matches the copy")) }
            log(t("Возвращаю первую область как в копии", "Restoring the first area from the copy"))
            report(.willWrite)
            try prepare()
            // Upwards, so the header of the other program disappears first.
            for sector in ReceiverBase.chunks(Self.area) where try differs(copy, sector) {
                for page in stride(from: sector.lowerBound, to: sector.upperBound, by: 0x100) where try differs(copy, page..<page + 0x100) {
                    try GipRegionWriter(session: session, permit: permit).write(Array(copy[page..<page + 0x100]), at: UInt32(page), largeErase: false)
                }
            }
            try intact(); try matches(Array(copy[Self.area]), at: Self.area.lowerBound)
        }
    }

    /// The whole way back was compared with the copy when the new program was added. Here one
    /// checksum covers the program to return to. With that program complete, any other header may
    /// be cleared, also one that an interrupted write left behind.
    private static func quickUndo(_ bases: [ReceiverBase], new: ReceiverImage, session: GipSession, permit: WritePermit, _ report: (Event) -> Void) throws {
        // The version request must come first: without it 5.2.1 drops the connection at the first checksum.
        // The same request and one checksum prove the model and the loader.
        _ = try ReceiverUpdate(image: new, session: session).inspect()
        // Two requests for one known program, one more request to choose among several.
        let base: ReceiverBase
        if bases.count == 1 {
            base = bases[0]
            guard try session.checksum(address: UInt32(base.whole.start), length: UInt32(base.whole.count)) == base.whole.sum else { throw Failure.otherDevice(base.whole.start) }
        } else {
            guard let found = try ReceiverBase.find(bases, session) else { throw Failure.single }
            base = found
        }
        let header = try session.checksum(address: UInt32(Self.area.lowerBound), length: 32) // Asked once: every request takes 0.1 s.
        let unused = [Self.zeros, [UInt8](repeating: 0xFF, count: 32)].map { GipCodec.crc16($0) }
        if unused.contains(header) { throw Failure.stopped }
        report(.willWrite)
        try ReceiverSwitch(base: base, new: new, session: session, permit: permit).clear()
    }

    /// The receiver confirms a frame within 8 ms. Waiting a whole second for a lost one would use
    /// up the time there is.
    static let quick = GipSession.Timing(acknowledgement: 0.1, reply: 1, frameAttempts: 10, requestAttempts: 1)

    /// `next` returns the receiver as soon as it is there, and nil when time is up.
    /// A lost connection only means another try: the header is either still there or cleared.
    static func quickUndo(bases: [ReceiverBase], new: ReceiverImage, timing: GipSession.Timing = quick, note: @escaping (String) -> Void = { _ in }, next: () throws -> (any GipLink)?, report: (Event) -> Void) throws {
        report(.waiting(t("Ищу донгл. Если он уже в Mac, выньте его и через пару секунд вставьте снова.", "Looking for the dongle. If it is already in the Mac, unplug it and plug it in again after a few seconds.")))
        while true {
            do {
                guard let link = try next() else { break }
                let session = GipSession(link: link, timing: timing)
                session.note = note
                try session.open()
                return try quickUndo(bases, new: new, session: session, permit: .firstArea(link, headerOnly: true), report)
            } catch let error as Failure { throw error }
            catch let error as ReceiverUpdate.Failure { throw error }
            catch { report(.waiting(t("Не получилось. Выньте донгл и через пару секунд вставьте его снова.", "That did not work. Unplug the dongle and plug it in again after a few seconds."))) }
        }
        throw Failure.missed
    }

    /// What the owner should do after an error. `started`: the first change was sent.
    /// The program to go back to is checked before the first change and is never written.
    static func advice(after error: Error, started: Bool) -> String {
        if case .spread = error as? Failure { return t("НЕ ВЫНИМАЙТЕ донгл и ничего не запускайте. Покажите журнал разработчику.", "DO NOT UNPLUG the dongle or start anything. Show the journal to the developer.") }
        if error as? Failure == .unsure { return t("НЕ ВЫНИМАЙТЕ донгл. Закройте сообщение, выберите Xbox One, Series и нажмите «Настроить донгл».", "DO NOT UNPLUG the dongle. Close this message, choose Xbox One, Series and click “Set Up the Dongle”.") }
        if error as? Failure == .single { return t("Ничего не записано. Выньте донгл, вставьте снова и подождите десять секунд. Если он за это время уходит в режим Xbox 360, вернуть его можно только официальной программой GameSir на Windows.", "Nothing was written. Unplug the dongle, plug it in again and wait ten seconds. If it goes to Xbox 360 mode by then, only GameSir's own Windows app can bring it back.") }
        if error as? Failure == .wide { return t("Прежняя прошивка цела. Выньте донгл и больше не прошивайте его этой программой.", "The previous firmware is intact. Unplug the dongle and do not write to it with this app again.") }
        if error as? Failure == .stopped { return t("Это нормально. После этого запустится прежняя прошивка.", "This is normal. The previous firmware will start then.") }
        if error as? Failure == .missed { return t("Прежняя прошивка цела. Попробуйте ещё раз и вставляйте донгл прямо в Mac, без переходника.", "The previous firmware is intact. Try again and plug the dongle straight into the Mac, without a hub.") }
        return started ? t("Прежняя прошивка цела, её не меняли. Выньте донгл, вставьте снова и повторите.", "The previous firmware is intact and was not changed. Unplug the dongle, plug it in again and repeat.")
            : t("В этом запуске ничего не записано.", "Nothing was written this time.")
    }

    private static let zeros = [UInt8](repeating: 0, count: 32)
    private var update: ReceiverUpdate { ReceiverUpdate(image: new, session: session) }

    /// Before the first erase: nothing in the first area may start, and one request must erase one page.
    private func prepare() throws {
        let header = try session.checksum(address: UInt32(Self.area.lowerBound), length: 32)
        if ![Self.zeros, [UInt8](repeating: 0xFF, count: 32)].contains(where: { GipCodec.crc16($0) == header }) { try clear() }
        try GipRegionWriter(session: session, permit: permit).probe(0x20000)
        try intact()
    }

    private func clear() throws {
        try session.change(.program(address: UInt32(Self.area.lowerBound), bytes: Self.zeros), permit: permit)
        guard try retired() else { throw Failure.mismatch(Self.area.lowerBound) }
    }

    /// The header in the first area is cleared.
    private func retired() throws -> Bool {
        try session.checksum(address: UInt32(Self.area.lowerBound), length: 32) == GipCodec.crc16(Self.zeros)
    }

    private func intact() throws { if let address = try changed(base.kept) { throw Failure.spread(address) } }
    private func matches(_ bytes: [UInt8], at start: Int) throws { if let address = try mismatch(bytes, at: start) { throw Failure.mismatch(address) } }

    private func changed(_ parts: [ReceiverBase.Part]) throws -> Int? {
        try parts.first { try session.checksum(address: UInt32($0.start), length: UInt32($0.count)) != $0.sum }?.start
    }
    /// Where the memory first differs from `bytes`.
    private func mismatch(_ bytes: [UInt8], at start: Int) throws -> Int? {
        try ([0..<32] + ReceiverBase.chunks(0..<bytes.count)).first {
            try session.checksum(address: UInt32(start + $0.lowerBound), length: UInt32($0.count)) != FlashCRC.of(bytes[$0])
        }.map { start + $0.lowerBound }
    }
    private func differs(_ memory: [UInt8], _ range: Range<Int>) throws -> Bool {
        try session.checksum(address: UInt32(range.lowerBound), length: UInt32(range.count)) != FlashCRC.of(memory[range])
    }
}
