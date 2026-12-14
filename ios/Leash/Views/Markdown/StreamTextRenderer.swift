import SwiftUI

/// Snapshot of one block's pacing state passed into `StreamTextRenderer` on each frame.
struct StreamRenderState {
    let effect: StreamEffect
    let plainChars: [Character]
    let blockStartOffset: Int
    let shownCount: Int
    let front: Double
    let coastSpeed: Double
    let now: CFTimeInterval
    let birthTimes: [CFTimeInterval]
    let fontSize: CGFloat
    let isDark: Bool
    let reducedMotion: Bool
    let baseInk: StreamColorMath.RGB
    let displayScale: CGFloat
    let monospaced: Bool
    let isBlockSettled: Bool
}

/// Five-effect SwiftUI `TextRenderer` (`Soft edge`, `Decode`, `Pixel trail`, `Blur in`, `Rise`).
/// Never alters settled text size or line breaks; once settled, draws runs directly with zero filter cost.
struct StreamTextRenderer: TextRenderer {
    let state: StreamRenderState

    var displayPadding: EdgeInsets {
        switch state.effect {
        case .blurIn:
            let pad = ceil(state.fontSize * StreamTokens.blurInRadiusEm * 2) + 1
            return EdgeInsets(top: pad, leading: pad, bottom: pad, trailing: pad)
        case .rise:
            let pad = ceil(state.fontSize * (StreamTokens.riseDistanceEm + StreamTokens.riseBlurEm * 2)) + 1
            return EdgeInsets(top: pad, leading: pad, bottom: pad, trailing: pad)
        case .pixelTrail:
            let pad = ceil(state.fontSize * StreamTokens.pixelSizeEm * 6)
            return EdgeInsets(top: pad, leading: pad, bottom: 4, trailing: 4)
        case .softEdge, .decode:
            return EdgeInsets(top: 2, leading: 2, bottom: 2, trailing: 2)
        }
    }

    func draw(layout: Text.Layout, in ctx: inout GraphicsContext) {
        if state.isBlockSettled {
            for line in layout { ctx.draw(line) }
            return
        }

        var totalGlyphs = 0
        for line in layout {
            for run in line { totalGlyphs += run.count }
        }
        guard totalGlyphs > 0 else { return }

        let charCount = max(1, state.plainChars.count)
        let scale = Double(charCount) / Double(totalGlyphs)

        if state.reducedMotion {
            drawReducedMotion(layout: layout, scale: scale, in: &ctx)
            return
        }

        switch state.effect {
        case .softEdge:
            drawSoftEdge(layout: layout, scale: scale, in: &ctx)
        case .decode:
            drawDecode(layout: layout, scale: scale, in: &ctx)
        case .pixelTrail:
            drawPixelTrail(layout: layout, scale: scale, in: &ctx)
        case .blurIn:
            drawBlurIn(layout: layout, scale: scale, in: &ctx)
        case .rise:
            drawRise(layout: layout, scale: scale, in: &ctx)
        }
    }

    // MARK: - Helpers

    @inline(__always)
    private func localIndex(forGlyph g: Int, scale: Double) -> Int {
        min(max(0, state.plainChars.count - 1), Int(Double(g) * scale))
    }

    @inline(__always)
    private func birthTime(forLocalIndex idx: Int) -> CFTimeInterval? {
        guard idx >= 0 && idx < state.birthTimes.count else { return nil }
        let t = state.birthTimes[idx]
        return t >= 0 ? t : nil
    }

    @inline(__always)
    private func effectiveDistance(local: Int, globalPos: Int) -> Double {
        let frontDist = state.front - Double(globalPos)
        guard let born = birthTime(forLocalIndex: local) else { return frontDist }
        let ageDist = max(0, state.now - born) * state.coastSpeed
        return max(frontDist, ageDist)
    }

    // MARK: - Reduced Motion (150ms gentle fade, no blur/movement/stand-ins/pixels)

    private func drawReducedMotion(layout: Text.Layout, scale: Double, in ctx: inout GraphicsContext) {
        let dur = StreamTokens.reducedMotionFadeDuration
        var g = 0
        for line in layout {
            for run in line {
                let firstG = g
                g += run.count
                let firstLocal = localIndex(forGlyph: firstG, scale: scale)
                let lastLocal = localIndex(forGlyph: g - 1, scale: scale)
                if state.blockStartOffset + firstLocal >= state.shownCount { continue }
                if state.blockStartOffset + lastLocal < state.shownCount,
                   let bornLast = birthTime(forLocalIndex: lastLocal),
                   (state.now - bornLast) >= dur {
                    ctx.draw(run)
                    continue
                }
                for (i, slice) in run.enumerated() {
                    let local = localIndex(forGlyph: firstG + i, scale: scale)
                    guard state.blockStartOffset + local < state.shownCount,
                          let born = birthTime(forLocalIndex: local) else { continue }
                    let age = state.now - born
                    if age <= 0 { continue }
                    if age >= dur {
                        ctx.draw(slice, options: .disablesSubpixelQuantization)
                        continue
                    }
                    var c = ctx
                    c.opacity = StreamColorMath.easeOut(age / dur)
                    c.draw(slice, options: .disablesSubpixelQuantization)
                }
            }
        }
    }

    // MARK: - 1. Soft edge (by letter behind front, OKLab mix toward OKLCH)

    private func drawSoftEdge(layout: Text.Layout, scale: Double, in ctx: inout GraphicsContext) {
        let edge = StreamTokens.softEdgeWidth
        let colorSpan = StreamTokens.softEdgeColorMultiplier * edge
        let lVal = state.isDark ? StreamTokens.darkOklchL : StreamTokens.lightOklchL
        let cVal = state.isDark ? StreamTokens.darkOklchC : StreamTokens.lightOklchC

        var g = 0
        for line in layout {
            for run in line {
                let firstG = g
                g += run.count
                let firstLocal = localIndex(forGlyph: firstG, scale: scale)
                let lastLocal = localIndex(forGlyph: g - 1, scale: scale)
                let firstGlobal = state.blockStartOffset + firstLocal
                let lastGlobal = state.blockStartOffset + lastLocal
                if firstGlobal >= state.shownCount { continue }
                if lastGlobal < state.shownCount && effectiveDistance(local: lastLocal, globalPos: lastGlobal) >= colorSpan {
                    ctx.draw(run)
                    continue
                }
                for (i, slice) in run.enumerated() {
                    let local = localIndex(forGlyph: firstG + i, scale: scale)
                    let globalPos = state.blockStartOffset + local
                    guard globalPos < state.shownCount else { continue }
                    let dist = effectiveDistance(local: local, globalPos: globalPos)
                    if dist <= 0 { continue }
                    if dist >= colorSpan {
                        ctx.draw(slice, options: .disablesSubpixelQuantization)
                        continue
                    }
                    let alpha = min(1.0, dist / edge)
                    let u = min(1.0, dist / colorSpan)
                    let h = StreamTokens.softEdgeHueCenter + StreamTokens.softEdgeHueSpan * (0.5 - u)
                    let mixAmount = StreamTokens.softEdgeTint * (1.0 - u * u)
                    let mixed = StreamColorMath.mixInOKLab(
                        base: state.baseInk,
                        oklchL: lVal,
                        oklchC: cVal,
                        hDegrees: h,
                        amount: mixAmount
                    )
                    let rect = slice.typographicBounds.rect.insetBy(dx: -2, dy: -2)
                    var c = ctx
                    c.opacity = alpha
                    c.drawLayer { layer in
                        layer.draw(slice, options: .disablesSubpixelQuantization)
                        layer.blendMode = .sourceAtop
                        layer.fill(Path(rect), with: .color(mixed))
                    }
                }
            }
        }
    }

    // MARK: - 2. Decode (width-matched flickering stand-ins behind front)

    private func drawDecode(layout: Text.Layout, scale: Double, in ctx: inout GraphicsContext) {
        let tail = StreamTokens.decodeTail
        let tick = Int(state.now / StreamTokens.decodeFlickerSeconds)
        let lVal = state.isDark ? StreamTokens.darkOklchL : StreamTokens.lightOklchL
        let cVal = state.isDark ? StreamTokens.darkOklchC : StreamTokens.lightOklchC
        let standInFont: Font = state.monospaced
            ? .system(size: state.fontSize, design: .monospaced)
            : .system(size: state.fontSize)

        var g = 0
        for line in layout {
            for run in line {
                let firstG = g
                g += run.count
                let firstLocal = localIndex(forGlyph: firstG, scale: scale)
                let lastLocal = localIndex(forGlyph: g - 1, scale: scale)
                let firstGlobal = state.blockStartOffset + firstLocal
                let lastGlobal = state.blockStartOffset + lastLocal
                if firstGlobal >= state.shownCount { continue }
                if lastGlobal < state.shownCount && effectiveDistance(local: lastLocal, globalPos: lastGlobal) >= tail {
                    ctx.draw(run)
                    continue
                }
                for (i, slice) in run.enumerated() {
                    let local = localIndex(forGlyph: firstG + i, scale: scale)
                    let globalPos = state.blockStartOffset + local
                    guard globalPos < state.shownCount else { continue }
                    let dist = effectiveDistance(local: local, globalPos: globalPos)
                    if dist <= 0 { continue }
                    if dist >= tail {
                        ctx.draw(slice, options: .disablesSubpixelQuantization)
                        continue
                    }
                    guard local < state.plainChars.count,
                          let standIn = StreamColorMath.decodeStandIn(for: state.plainChars[local], position: globalPos, tick: tick) else {
                        continue
                    }
                    let t = min(1.0, max(0.0, dist / tail))
                    let h = StreamTokens.decodeHueCenter + StreamTokens.decodeHueSpan * (0.5 - t)
                    let alpha = StreamTokens.decodeStrength * (0.55 + 0.45 * t)
                    let color = StreamColorMath.oklchColor(l: lVal, c: cVal, hDegrees: h, opacity: alpha)
                    let rect = slice.typographicBounds.rect
                    let resolved = ctx.resolve(Text(String(standIn)).font(standInFont).foregroundStyle(color))
                    ctx.draw(resolved, at: CGPoint(x: rect.midX, y: rect.midY), anchor: .center)
                }
            }
        }
    }

    // MARK: - 3. Pixel trail (coarse -> finer quantized blocks + drifting solid particles)

    private func drawPixelTrail(layout: Text.Layout, scale: Double, in ctx: inout GraphicsContext) {
        let coarseSpan = StreamTokens.pixelCoarseLetters
        let totalSpan = coarseSpan + StreamTokens.pixelFineLetters
        let pxStep = 1.0 / max(1.0, state.displayScale)
        let minBlock = 2.0 * pxStep
        let coarseP = max(minBlock, (state.fontSize * StreamTokens.pixelSizeEm / pxStep).rounded() * pxStep)
        let fineP = max(minBlock, ((coarseP * 0.5) / pxStep).rounded() * pxStep)
        let inkColor = Color(.sRGB, red: state.baseInk.r, green: state.baseInk.g, blue: state.baseInk.b, opacity: 1.0)

        struct PendingPixel {
            let rect: CGRect
            let char: Character
            let blockSize: CGFloat
            let globalPos: Int
            let age: Double
            let drawGlyphBlocks: Bool
        }
        var pending: [PendingPixel] = []

        var g = 0
        for line in layout {
            for run in line {
                let firstG = g
                g += run.count
                let firstLocal = localIndex(forGlyph: firstG, scale: scale)
                let lastLocal = localIndex(forGlyph: g - 1, scale: scale)
                let firstGlobal = state.blockStartOffset + firstLocal
                let lastGlobal = state.blockStartOffset + lastLocal
                if firstGlobal >= state.shownCount { continue }
                let lastAge = birthTime(forLocalIndex: lastLocal).map { state.now - $0 } ?? 10
                if lastGlobal < state.shownCount
                    && effectiveDistance(local: lastLocal, globalPos: lastGlobal) >= totalSpan
                    && lastAge >= StreamTokens.pixelParticleDuration {
                    ctx.draw(run)
                    continue
                }
                for (i, slice) in run.enumerated() {
                    let local = localIndex(forGlyph: firstG + i, scale: scale)
                    let globalPos = state.blockStartOffset + local
                    guard globalPos < state.shownCount else { continue }
                    let dist = effectiveDistance(local: local, globalPos: globalPos)
                    if dist <= 0 { continue }
                    let age = birthTime(forLocalIndex: local).map { state.now - $0 } ?? 10
                    if dist >= totalSpan {
                        ctx.draw(slice, options: .disablesSubpixelQuantization)
                        if age >= 0 && age < StreamTokens.pixelParticleDuration && local < state.plainChars.count {
                            pending.append(PendingPixel(
                                rect: slice.typographicBounds.rect,
                                char: state.plainChars[local],
                                blockSize: coarseP,
                                globalPos: globalPos,
                                age: age,
                                drawGlyphBlocks: false
                            ))
                        }
                        continue
                    }
                    guard local < state.plainChars.count else { continue }
                    let ch = state.plainChars[local]
                    if ch.isWhitespace || ch.isNewline { continue }
                    let p = dist < coarseSpan ? coarseP : fineP
                    pending.append(PendingPixel(
                        rect: slice.typographicBounds.rect,
                        char: ch,
                        blockSize: p,
                        globalPos: globalPos,
                        age: age,
                        drawGlyphBlocks: true
                    ))
                }
            }
        }

        guard !pending.isEmpty else { return }
        // Draw the pixel layer at 45% opacity; particles and blocks remain solid ink inside the layer.
        var layerCtx = ctx
        layerCtx.opacity = StreamTokens.pixelLayerOpacity
        layerCtx.drawLayer { layer in
            for item in pending {
                let mask = StreamPixelGlyphs.mask(
                    for: item.char,
                    fontSize: state.fontSize,
                    monospaced: state.monospaced,
                    blockPoints: item.blockSize
                )
                let p = item.blockSize
                let originX = (item.rect.minX / pxStep).rounded() * pxStep
                let originY = (item.rect.minY / pxStep).rounded() * pxStep
                if item.drawGlyphBlocks {
                    for b in mask.blocks {
                        let bx = originX + CGFloat(b.col) * p
                        let by = originY + CGFloat(b.row) * p
                        layer.fill(Path(CGRect(x: bx, y: by, width: p, height: p)), with: .color(inkColor))
                    }
                }
                if !mask.blocks.isEmpty && item.age >= 0 && item.age < StreamTokens.pixelParticleDuration {
                    let progress = StreamColorMath.easeOut(item.age / StreamTokens.pixelParticleDuration)
                    let sizeFactor: CGFloat = item.age < (StreamTokens.pixelParticleDuration * 0.5) ? 1.0 : 0.5
                    let partSize = max(pxStep, (p * sizeFactor / pxStep).rounded() * pxStep)
                    for k in 0..<StreamTokens.pixelParticlesPerLetter {
                        let h = StreamColorMath.hash(position: item.globalPos, tick: k + 17)
                        let block = mask.blocks[Int(h % UInt64(mask.blocks.count))]
                        let backBlocks = 2.0 + Double((h >> 8) % 4)   // 2..5 blocks back
                        let upBlocks = 1.0 + Double((h >> 16) % 3)    // 1..3 blocks up
                        let dx = -CGFloat(backBlocks * progress) * p
                        let dy = -CGFloat(upBlocks * progress) * p
                        let px = ((originX + CGFloat(block.col) * p + dx) / pxStep).rounded() * pxStep
                        let py = ((originY + CGFloat(block.row) * p + dy) / pxStep).rounded() * pxStep
                        layer.fill(Path(CGRect(x: px, y: py, width: partSize, height: partSize)), with: .color(inkColor))
                    }
                }
            }
        }
    }

    // MARK: - 4. Blur in (400ms ease-out opacity, 0.09em blur clears within first 60%)

    private func drawBlurIn(layout: Text.Layout, scale: Double, in ctx: inout GraphicsContext) {
        let dur = StreamTokens.blurInDuration
        let blurEnd = dur * StreamTokens.blurInSharpAtFraction
        let maxBlur = state.fontSize * StreamTokens.blurInRadiusEm

        var g = 0
        for line in layout {
            for run in line {
                let firstG = g
                g += run.count
                let firstLocal = localIndex(forGlyph: firstG, scale: scale)
                let lastLocal = localIndex(forGlyph: g - 1, scale: scale)
                if state.blockStartOffset + firstLocal >= state.shownCount { continue }
                if state.blockStartOffset + lastLocal < state.shownCount,
                   let bornLast = birthTime(forLocalIndex: lastLocal),
                   (state.now - bornLast) >= dur {
                    ctx.draw(run)
                    continue
                }
                for (i, slice) in run.enumerated() {
                    let local = localIndex(forGlyph: firstG + i, scale: scale)
                    guard state.blockStartOffset + local < state.shownCount,
                          let born = birthTime(forLocalIndex: local) else { continue }
                    let age = state.now - born
                    if age <= 0 { continue }
                    if age >= dur {
                        ctx.draw(slice, options: .disablesSubpixelQuantization)
                        continue
                    }
                    var c = ctx
                    c.opacity = StreamColorMath.easeOut(age / dur)
                    if age < blurEnd {
                        let blurClear = StreamColorMath.easeOut(age / blurEnd)
                        let radius = maxBlur * CGFloat(1.0 - blurClear)
                        if radius >= 0.12 {
                            c.addFilter(.blur(radius: radius))
                        }
                    }
                    c.draw(slice, options: .disablesSubpixelQuantization)
                }
            }
        }
    }

    // MARK: - 5. Rise (500ms ease-out opacity + 0.13em rise + 0.06em blur clear)

    private func drawRise(layout: Text.Layout, scale: Double, in ctx: inout GraphicsContext) {
        let dur = StreamTokens.riseDuration
        let maxRise = state.fontSize * StreamTokens.riseDistanceEm
        let maxBlur = state.fontSize * StreamTokens.riseBlurEm

        var g = 0
        for line in layout {
            for run in line {
                let firstG = g
                g += run.count
                let firstLocal = localIndex(forGlyph: firstG, scale: scale)
                let lastLocal = localIndex(forGlyph: g - 1, scale: scale)
                if state.blockStartOffset + firstLocal >= state.shownCount { continue }
                if state.blockStartOffset + lastLocal < state.shownCount,
                   let bornLast = birthTime(forLocalIndex: lastLocal),
                   (state.now - bornLast) >= dur {
                    ctx.draw(run)
                    continue
                }
                for (i, slice) in run.enumerated() {
                    let local = localIndex(forGlyph: firstG + i, scale: scale)
                    guard state.blockStartOffset + local < state.shownCount,
                          let born = birthTime(forLocalIndex: local) else { continue }
                    let age = state.now - born
                    if age <= 0 { continue }
                    if age >= dur {
                        ctx.draw(slice, options: .disablesSubpixelQuantization)
                        continue
                    }
                    let p = StreamColorMath.easeOut(age / dur)
                    var c = ctx
                    c.opacity = p
                    c.translateBy(x: 0, y: maxRise * CGFloat(1.0 - p))
                    let radius = maxBlur * CGFloat(1.0 - p)
                    if radius >= 0.12 {
                        c.addFilter(.blur(radius: radius))
                    }
                    c.draw(slice, options: .disablesSubpixelQuantization)
                }
            }
        }
    }
}
