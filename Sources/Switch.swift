import Foundation

/// Turns the Xbox mode for Bluetooth on or off.
///
/// A complete unchanged firmware stays in the first area. The loader starts the second area
/// when both are complete, so only that one is switched. Loader copies and settings are never written.
struct Switch {
    enum Failure: LocalizedError, Equatable {
        case device, firmware, missing
        var errorDescription: String? {
            switch self {
            case .device: return t("Это не GameSir G7 Pro и не G7 Pro Wuchang. Ничего не записано.", "This is not a GameSir G7 Pro or G7 Pro Wuchang. Nothing was written.")
            case .firmware: return t("В геймпаде нет ни одной целой прошивки. Ничего не записано.", "The controller holds no complete firmware. Nothing was written.")
            case .missing: return t("Нет файла прошивки для этого геймпада. Ничего не записано.", "The firmware file for this controller is missing. Nothing was written.")
            }
        }
    }

    /// Rewrites the changed sectors of one area while the other one is complete.
    struct Run: Equatable {
        let area: Flash.Area
        let current: [UInt8], target: [UInt8]
        /// The header sector goes first: erasing it switches the area off before anything else changes.
        var addresses: [Int] {
            stride(from: area.sectors.lowerBound, to: area.sectors.upperBound, by: Flash.sector)
                .filter { current[$0..<$0 + Flash.sector] != target[$0..<$0 + Flash.sector] }
        }
    }

    /// 5.4.4 and 2.4.4.
    private let wuchang: Firmware, ordinary: Firmware?
    /// Unchanged programs from files, for a controller that does not hold the wanted one.
    var files: [[UInt8]] = []

    init(firmware: Firmware = .wuchang544, files: [[UInt8]] = []) {
        wuchang = firmware; self.files = files
        ordinary = firmware.retail.isEmpty ? nil : firmware.retail == Firmware.retail244.program ? .retail244
            : Firmware(name: "", version: "", product: "", loader: "", program: firmware.retail, edits: [])
    }
    private var families: [Firmware] { [wuchang] + (ordinary.map { [$0] } ?? []) }
    /// The family of a program, changed or not.
    private func family(_ program: [UInt8]) -> Firmware? { families.first { Codec.sha256(program) == $0.program || $0.restored(program) != nil } }

    /// 5 or 2 for the program that starts from this memory, or nil for one that is not known.
    func line(_ now: [UInt8]) -> Int? {
        (Flash.program(now, .second) ?? Flash.program(now, .first)).flatMap(family).map { $0.program == wuchang.program ? 5 : 2 }
    }

    /// The next run for this memory, or nil when nothing is left to do. At most two runs are needed.
    /// The second area gets the wanted program. The first keeps an unchanged known one, or the one the controller came with.
    func next(_ target: Helper.Target, over now: [UInt8]) throws -> Run? {
        guard now.count == Flash.size, wuchang.acceptsLoader(now) else { throw Failure.device }
        let first = Flash.program(now, .first), second = Flash.program(now, .second), found = [first, second].compactMap { $0 }
        guard let running = second ?? first else { throw Failure.firmware }
        func stock(_ firmware: Firmware) -> [UInt8]? {
            (found + files).first { Codec.sha256($0) == firmware.program } ?? found.lazy.compactMap(firmware.restored).first
        }
        let current = family(running)
        // Turning the mode on or off keeps the version line, so the controller still fits its dongle.
        let own = current ?? (Firmware.madeOrdinary(now) ? ordinary ?? wuchang : wuchang)
        let firmware: Firmware
        switch target {
        case .xbox, .off: firmware = own
        case .both, .stock: firmware = wuchang
        case .retail: guard let ordinary else { throw Failure.missing }; firmware = ordinary
        }
        guard let plain = stock(firmware) else { throw Failure.missing }
        let changed = target == .xbox || target == .both
        guard let wanted = changed ? firmware.edited(plain) : plain else { throw Failure.missing }
        let spare = current.flatMap(stock) ?? plain

        if first == nil { return run(.first, spare, now) }
        if second == wanted { return nil }
        // A second program runs. Only then the first may be replaced, if it is not a proven one, or if it belongs to the
        // other line: after an interruption that one would start and stand for the controller's own.
        let keepsLine = target == .xbox || target == .off
        if second != nil, let first, first != spare, keepsLine || !families.contains(where: { Codec.sha256(first) == $0.program }) { return run(.first, spare, now) }
        return run(.second, wanted, now)
    }

    private func run(_ area: Flash.Area, _ program: [UInt8], _ now: [UInt8]) -> Run {
        var target = now
        target.replaceSubrange(area.sectors, with: repeatElement(0xFF, count: area.sectors.count))
        target.replaceSubrange(area.start..<area.start + program.count, with: program)
        return Run(area: area, current: now, target: target)
    }
}

/// Carries out one run and checks all memory.
struct Writer {
    enum Failure: LocalizedError, Equatable {
        case unsafe, changed, verify(Int), other(Int), cleared, unsure, wide
        var errorDescription: String? {
            switch self {
            case .unsafe: return t("Нет целой запасной прошивки. Запись запрещена.", "There is no complete spare firmware. Writing is refused.")
            case .changed: return t("Память изменилась после чтения, поэтому запись остановлена.", "The memory changed after it was read, so writing was stopped.")
            case .verify(let address): return String(format: t("Проверка после записи не прошла: 0x%05X.", "Verification failed: 0x%05X."), address)
            case .other(let address): return String(format: t("Изменилась память, которую менять нельзя: 0x%05X.", "Memory that must not change has changed: 0x%05X."), address)
            case .cleared: return t("Последняя страница записалась с ошибкой, поэтому программа сразу отключила эту копию.", "The last page was written with an error, so that copy was disabled at once.")
            case .wide: return t("Память этого геймпада устроена иначе, программа его не поддерживает.", "The memory of this controller works differently. The app does not support it.")
            case .unsure: return t("Связь прервалась в самом конце записи.", "The connection broke at the very end.")
            }
        }
    }

    let session: BootSession

    /// The header page is written alone and last, after everything else was read back. Until then
    /// the loader does not accept this area, and the other one starts.
    func run(_ run: Switch.Run, progress: (Double) -> Void = { _ in }) throws {
        let other: Flash.Area = run.area == .first ? .second : .first
        guard Flash.programLength(run.current, other) != nil, Flash.programLength(run.target, run.area) != nil,
              run.current[..<run.area.sectors.lowerBound] == run.target[..<run.area.sectors.lowerBound],
              run.current[run.area.sectors.upperBound...] == run.target[run.area.sectors.upperBound...] else { throw Failure.unsafe }
        guard try session.readAll() == run.current else { throw Failure.changed }

        let header = run.area.start, blank = [UInt8](repeating: 0xFF, count: Flash.page)
        let permit = session.permit(for: run.area)
        var expected = run.target
        expected.replaceSubrange(header..<header + Flash.page, with: blank)
        // The header sector is rewritten even if only the header page differs.
        var addresses = run.addresses.contains(run.area.head) ? run.addresses : [run.area.head] + run.addresses
        // The loader, the other program and the settings lie next to this area. So first prove in the middle of its own
        // 64 KB that one request erases one sector. Without its header this area does not start meanwhile.
        let mark = run.area.probe, zeros = [UInt8](repeating: 0, count: Flash.page)
        try session.program(header, zeros, permit: permit)
        try session.program(mark, zeros, permit: permit)
        try session.erase(mark + Flash.sector, permit: permit)
        guard try session.read(at: mark) == zeros else { throw Failure.wide }
        addresses = Set(addresses + [mark, mark + Flash.sector]).sorted()
        for (index, address) in addresses.enumerated() {
            let pages = stride(from: address, to: address + Flash.sector, by: Flash.page)
            try session.erase(address, permit: permit)
            for page in pages where expected[page..<page + Flash.page] != blank[...] {
                try session.program(page, Array(expected[page..<page + Flash.page]), permit: permit)
            }
            for page in pages where try session.read(at: page) != Array(expected[page..<page + Flash.page]) { throw Failure.verify(page) }
            progress(Double(index + 1) / Double(addresses.count))
        }
        let after = try session.readAll()
        if let address = after.indices.first(where: { after[$0] != expected[$0] }) {
            throw run.area.sectors.contains(address) ? Failure.verify(address) : Failure.other(address)
        }

        let page = Array(run.target[header..<header + Flash.page])
        do {
            try session.program(header, page, permit: permit)
            guard try session.read(at: header) == page else { throw Failure.verify(header) }
        } catch {
            do {
                try session.recover()
                if try session.read(at: header) == page { return } // Only the answer was lost.
                let zeros = [UInt8](repeating: 0, count: Flash.page)
                try session.program(header, zeros, permit: permit)
                guard try session.read(at: header) == zeros else { throw Failure.unsure }
            } catch { throw Failure.unsure }
            throw Failure.cleared
        }
    }
}
