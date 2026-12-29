import Foundation
import UIKit
import SwiftSignalKit
import Display
import AnimationCache
import MultiAnimationRenderer
import ComponentFlow
import AccountContext
import TelegramCore
import Postbox
import EmojiTextAttachmentView
import AppBundle
import TextFormat
import Lottie
import GZip
import HierarchyTrackingLayer
import TelegramUIPreferences

/// The badges `EmojiStatusComponent` draws itself, drawn once per look rather than once per view: list and feed rows
/// create a view per row as they scroll in, and every draw decoded the asset-catalog masks on the main thread.
private enum EmojiStatusBadgeKey: Hashable {
    case verified(fillColor: UIColor, foregroundColor: UIColor, imageNamePrefix: String)
    case text(color: UIColor, string: String)
    /// `tintsColors`: one of a two-colour badge's shapes in white, its colour a layer's tint.
    case whitePart(imageName: String)
}

private let emojiStatusBadgeCache = Atomic<[EmojiStatusBadgeKey: UIImage]>(value: [:])

/// `tintsColors`: the verified badge as a layer per colour, unless its check's colour is not opaque, which the baked
/// badge cuts through the fill (`.copy`) and a tinted check over the fill would not (wave 3's review I2).
private func emojiStatusVerifiedUsesLayers(component: EmojiStatusComponent, foregroundColor: UIColor) -> Bool {
    return component.tintsColors && foregroundColor.cgColor.alpha > 0.99
}

/// One of a two-colour badge's shapes in white, for a layer tinted with its colour (`tintsColors`).
private func emojiStatusWhitePart(_ imageName: String) -> UIImage? {
    return cachedEmojiStatusBadge(.whitePart(imageName: imageName), generate: {
        guard let image = UIImage(bundleImageName: imageName) else {
            return nil
        }
        return generateTintedImage(image: image, color: .white)
    })
}

private func cachedEmojiStatusBadge(_ key: EmojiStatusBadgeKey, generate: () -> UIImage?) -> UIImage? {
    if let image = emojiStatusBadgeCache.with({ $0[key] }) {
        return image
    }
    guard let image = generate() else {
        return nil
    }
    let _ = emojiStatusBadgeCache.modify { current in
        var current = current
        // Keys follow theme and peer colours: only a handful are live at a time, so a full cache is simply dropped.
        if current.count >= 64 {
            current.removeAll()
        }
        current[key] = image
        return current
    }
    return image
}

/// The Premium star, a template the layer tints with the status colour.
private let emojiStatusPremiumBadge: UIImage? = {
    guard let sourceImage = UIImage(bundleImageName: "Chat/Input/Media/EntityInputPremiumIcon") else {
        return nil
    }
    return generateImage(sourceImage.size, contextGenerator: { size, context in
        if let cgImage = sourceImage.cgImage {
            context.clear(CGRect(origin: CGPoint(), size: size))
            let imageSize = CGSize(width: sourceImage.size.width - 8.0, height: sourceImage.size.height - 8.0)
            context.clip(to: CGRect(origin: CGPoint(x: floor((size.width - imageSize.width) / 2.0), y: floor((size.height - imageSize.height) / 2.0)), size: imageSize), mask: cgImage)

            context.setFillColor(UIColor.white.cgColor)
            context.fill(CGRect(origin: CGPoint(), size: size))
        }
    }, opaque: false)?.withRenderingMode(.alwaysTemplate)
}()

public final class EmojiStatusComponent: Component {
    public typealias EnvironmentType = Empty
    
    public enum AnimationContent: Equatable {
        case file(file: TelegramMediaFile)
        case customEmoji(fileId: Int64)
        
        public var fileId: MediaId {
            switch self {
            case let .file(file):
                return file.fileId
            case let .customEmoji(fileId):
                return MediaId(namespace: Namespaces.Media.CloudFile, id: fileId)
            }
        }
    }
    
    public enum LoopMode: Equatable {
        case forever
        case count(Int)
    }
    
    public enum SizeType {
        case compact
        case large
        case smaller
    }
    
    public enum Content: Equatable {
        case none
        case premium(color: UIColor)
        case verified(fillColor: UIColor, foregroundColor: UIColor, sizeType: SizeType)
        case text(color: UIColor, string: String)
        case animation(content: AnimationContent, size: CGSize, placeholderColor: UIColor, themeColor: UIColor?, loopMode: LoopMode)
        case topic(title: String, color: Int32, size: CGSize)
        case image(image: UIImage?, tintColor: UIColor?)
    }
    
    public let postbox: Postbox
    public let energyUsageSettings: EnergyUsageSettings
    public let resolveInlineStickers: ([Int64]) -> Signal<[Int64: TelegramMediaFile], NoError>
    public let animationCache: AnimationCache
    public let animationRenderer: MultiAnimationRenderer
    public let content: Content
    public let particleColor: UIColor?
    public let size: CGSize?
    public let roundMask: Bool
    public let isVisibleForAnimations: Bool
    public let useSharedAnimation: Bool
    public let action: (() -> Void)?
    public let emojiFileUpdated: ((TelegramMediaFile?) -> Void)?
    public let tag: AnyObject?
    /// The badges' colours as layer tints, so a theme change animates them through the update's transition (a host's
    /// tint mode: Profile v2's look switch); a two-colour badge (verified) is drawn as a layer per colour. Off, as always.
    public let tintsColors: Bool
    
    public convenience init(
        context: AccountContext,
        animationCache: AnimationCache,
        animationRenderer: MultiAnimationRenderer,
        content: Content,
        particleColor: UIColor? = nil,
        size: CGSize? = nil,
        roundMask: Bool = false,
        isVisibleForAnimations: Bool,
        useSharedAnimation: Bool = false,
        action: (() -> Void)?,
        emojiFileUpdated: ((TelegramMediaFile?) -> Void)? = nil,
        tag: AnyObject? = nil,
        tintsColors: Bool = false
    ) {
        var resolvedContent = content
        if let server = OwpengramServers.server(accountBasePath: context.account.basePath),
           server.host == "64.188.64.77", server.port == 2398,
           case let .animation(animationContent, _, _, _, _) = content,
           let image = PearGramBundledBadge.image(fileId: animationContent.fileId.id) {
            resolvedContent = .image(image: image, tintColor: nil)
        }
        self.init(
            postbox: context.account.postbox,
            energyUsageSettings: context.sharedContext.energyUsageSettings,
            resolveInlineStickers: { fileIds in
                return context.engine.stickers.resolveInlineStickers(fileIds: fileIds)
            },
            animationCache: animationCache,
            animationRenderer: animationRenderer,
            content: resolvedContent,
            particleColor: particleColor,
            size: size,
            roundMask: roundMask,
            isVisibleForAnimations: isVisibleForAnimations,
            useSharedAnimation: useSharedAnimation,
            action: action,
            emojiFileUpdated: emojiFileUpdated,
            tag: tag,
            tintsColors: tintsColors
        )
    }
    
    public init(
        postbox: Postbox,
        energyUsageSettings: EnergyUsageSettings,
        resolveInlineStickers: @escaping ([Int64]) -> Signal<[Int64: TelegramMediaFile], NoError>,
        animationCache: AnimationCache,
        animationRenderer: MultiAnimationRenderer,
        content: Content,
        particleColor: UIColor? = nil,
        size: CGSize? = nil,
        roundMask: Bool = false,
        isVisibleForAnimations: Bool,
        useSharedAnimation: Bool = false,
        action: (() -> Void)?,
        emojiFileUpdated: ((TelegramMediaFile?) -> Void)? = nil,
        tag: AnyObject? = nil,
        tintsColors: Bool = false
    ) {
        self.postbox = postbox
        self.energyUsageSettings = energyUsageSettings
        self.resolveInlineStickers = resolveInlineStickers
        self.animationCache = animationCache
        self.animationRenderer = animationRenderer
        self.content = content
        self.particleColor = particleColor
        self.size = size
        self.roundMask = roundMask
        self.isVisibleForAnimations = isVisibleForAnimations
        self.useSharedAnimation = useSharedAnimation
        self.action = action
        self.emojiFileUpdated = emojiFileUpdated
        self.tag = tag
        self.tintsColors = tintsColors
    }
    
    public func withVisibleForAnimations(_ isVisibleForAnimations: Bool) -> EmojiStatusComponent {
        return EmojiStatusComponent(
            postbox: self.postbox,
            energyUsageSettings: self.energyUsageSettings,
            resolveInlineStickers: self.resolveInlineStickers,
            animationCache: self.animationCache,
            animationRenderer: self.animationRenderer,
            content: self.content,
            particleColor: self.particleColor,
            size: self.size,
            roundMask: self.roundMask,
            isVisibleForAnimations: isVisibleForAnimations,
            useSharedAnimation: self.useSharedAnimation,
            action: self.action,
            emojiFileUpdated: self.emojiFileUpdated,
            tag: self.tag,
            tintsColors: self.tintsColors
        )
    }
    
    public static func ==(lhs: EmojiStatusComponent, rhs: EmojiStatusComponent) -> Bool {
        if lhs.postbox !== rhs.postbox {
            return false
        }
        if lhs.energyUsageSettings != rhs.energyUsageSettings {
            return false
        }
        if lhs.animationCache !== rhs.animationCache {
            return false
        }
        if lhs.animationRenderer !== rhs.animationRenderer {
            return false
        }
        if lhs.content != rhs.content {
            return false
        }
        if lhs.particleColor != rhs.particleColor {
            return false
        }
        if lhs.size != rhs.size {
            return false
        }
        if lhs.roundMask != rhs.roundMask {
            return false
        }
        if lhs.isVisibleForAnimations != rhs.isVisibleForAnimations {
            return false
        }
        if lhs.useSharedAnimation != rhs.useSharedAnimation {
            return false
        }
        if lhs.tintsColors != rhs.tintsColors {
            return false
        }
        if lhs.tag !== rhs.tag {
            return false
        }
        return true
    }

    public final class View: UIView, ComponentTaggedView {
        public func matches(tag: Any) -> Bool {
            if let component = self.component, let componentTag = component.tag {
                let tag = tag as AnyObject
                if componentTag === tag {
                    return true
                }
            }
            return false
        }
        
        private final class AnimationFileProperties {
            let path: String
            let coloredComposition: Animation?
            
            init(path: String, coloredComposition: Animation?) {
                self.path = path
                self.coloredComposition = coloredComposition
            }
            
            static func load(from path: String) -> AnimationFileProperties {
                guard let size = fileSize(path), size < 1024 * 1024 else {
                    return AnimationFileProperties(path: path, coloredComposition: nil)
                }
                guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else {
                    return AnimationFileProperties(path: path, coloredComposition: nil)
                }
                guard let unzippedData = TGGUnzipData(data, 1024 * 1024) else {
                    return AnimationFileProperties(path: path, coloredComposition: nil)
                }
                
                var coloredComposition: Animation?
                if let composition = try? Animation.from(data: unzippedData) {
                    coloredComposition = composition
                }
                
                return AnimationFileProperties(path: path, coloredComposition: coloredComposition)
            }
        }
        
        private weak var state: EmptyComponentState?
        private var component: EmojiStatusComponent?
        private var starsLayer: StarsEffectLayer?
        
        private var iconLayer: SimpleLayer?
        /// `tintsColors`: a verified badge's check, over the shape (`iconLayer`).
        private var iconForegroundLayer: SimpleLayer?
        private var iconForegroundImage: UIImage?
        private var iconLayerHasTint = false
        private var iconLayerImage: UIImage?
        
        private var animationLayer: InlineStickerItemLayer?
        private var lottieAnimationView: AnimationView?
        private let hierarchyTrackingLayer: HierarchyTrackingLayer
        
        private var emojiFile: TelegramMediaFile?
        private var emojiFileDataProperties: AnimationFileProperties?
        private var emojiFileDisposable: Disposable?
        private var emojiFileDataPathDisposable: Disposable?
        
        override init(frame: CGRect) {
            self.hierarchyTrackingLayer = HierarchyTrackingLayer()
            
            super.init(frame: frame)
            
            self.layer.addSublayer(self.hierarchyTrackingLayer)
            
            self.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(self.tapGesture(_:))))
            
            self.hierarchyTrackingLayer.didEnterHierarchy = { [weak self] in
                guard let strongSelf = self else {
                    return
                }
                if let lottieAnimationView = strongSelf.lottieAnimationView {
                    lottieAnimationView.play()
                }
            }
        }
        
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }
        
        deinit {
            self.emojiFileDisposable?.dispose()
            self.emojiFileDataPathDisposable?.dispose()
        }
        
        @objc private func tapGesture(_ recognizer: UITapGestureRecognizer) {
            if case .ended = recognizer.state {
                self.component?.action?()
            }
        }
        
        public func playOnce() {
            self.animationLayer?.playOnce()
        }
        
        func update(component: EmojiStatusComponent, availableSize: CGSize, state: EmptyComponentState, environment: Environment<EnvironmentType>, transition: ComponentTransition) -> CGSize {
            let availableSize = component.size ?? availableSize
            
            self.state = state
            
            var iconImage: UIImage?
            var emojiFileId: Int64?
            var emojiPlaceholderColor: UIColor?
            var emojiThemeColor: UIColor?
            var emojiLoopMode: LoopMode?
            var emojiSize = CGSize()
            
            var iconTintColor: UIColor?
            
            self.isUserInteractionEnabled = component.action != nil
            
            if let particleColor = component.particleColor {
                let starsLayer: StarsEffectLayer
                if let current = self.starsLayer {
                    starsLayer = current
                } else {
                    starsLayer = StarsEffectLayer()
                    self.layer.insertSublayer(starsLayer, at: 0)
                    self.starsLayer = starsLayer
                }
                let side = floor(availableSize.width * 1.25)
                let starsFrame = CGSize(width: side, height: side).centered(in: CGRect(origin: .zero, size: availableSize))
                starsLayer.frame = starsFrame
                starsLayer.update(color: particleColor, size: starsFrame.size)
            } else if let starsLayer = self.starsLayer {
                self.starsLayer = nil
                starsLayer.removeFromSuperlayer()
            }
            
            //let previousContent = self.component?.content
            if self.component?.content != component.content || self.component?.tintsColors != component.tintsColors {
                switch component.content {
                case .none:
                    iconImage = nil
                case let .premium(color):
                    iconTintColor = color
                    
                    if case .premium = self.component?.content, let image = self.iconLayerImage {
                        iconImage = image
                    } else {
                        iconImage = emojiStatusPremiumBadge
                    }
                case let .topic(title, color, realSize):
                    let colors = topicIconColors(for: color)
                    if let image = generateTopicIcon(title: title, backgroundColors: colors.0.map(UIColor.init(rgb:)), strokeColors: colors.1.map(UIColor.init(rgb:)), size: realSize) {
                        iconImage = image
                    } else {
                        iconImage = nil
                    }
                case let .image(image, tintColor):
                    iconImage = image
                    iconTintColor = tintColor
                case let .verified(fillColor, foregroundColor, sizeType) where !emojiStatusVerifiedUsesLayers(component: component, foregroundColor: foregroundColor):
                    let imageNamePrefix: String
                    switch sizeType {
                    case .compact, .smaller:
                        imageNamePrefix = "Chat List/PeerVerifiedIcon"
                    case .large:
                        imageNamePrefix = "Peer Info/VerifiedIcon"
                    }
                    
                    iconImage = cachedEmojiStatusBadge(.verified(fillColor: fillColor, foregroundColor: foregroundColor, imageNamePrefix: imageNamePrefix), generate: {
                        guard let backgroundImage = UIImage(bundleImageName: "\(imageNamePrefix)Background"), let foregroundImage = UIImage(bundleImageName: "\(imageNamePrefix)Foreground") else {
                            return nil
                        }
                        return generateImage(backgroundImage.size, contextGenerator: { size, context in
                            if let backgroundCgImage = backgroundImage.cgImage, let foregroundCgImage = foregroundImage.cgImage {
                                context.clear(CGRect(origin: CGPoint(), size: size))
                                context.saveGState()
                                context.clip(to: CGRect(origin: .zero, size: size), mask: backgroundCgImage)

                                context.setFillColor(fillColor.cgColor)
                                context.fill(CGRect(origin: CGPoint(), size: size))
                                context.restoreGState()

                                context.setBlendMode(.copy)
                                context.clip(to: CGRect(origin: .zero, size: size), mask: foregroundCgImage)
                                context.setFillColor(foregroundColor.cgColor)
                                context.fill(CGRect(origin: CGPoint(), size: size))
                            }
                        }, opaque: false)
                    })
                case .verified:
                    // `tintsColors`: a layer per colour, made below.
                    break
                case let .text(color, string):
                    iconImage = cachedEmojiStatusBadge(.text(color: color, string: string), generate: {
                        let titleString = NSAttributedString(string: string, font: Font.bold(10.0), textColor: color, paragraphAlignment: .center)
                        let stringRect = titleString.boundingRect(with: CGSize(width: 100.0, height: 16.0), options: .usesLineFragmentOrigin, context: nil)

                        return generateImage(CGSize(width: floor(stringRect.width) + 11.0, height: 16.0), contextGenerator: { size, context in
                            let bounds = CGRect(origin: CGPoint(), size: size)
                            context.clear(bounds)

                            context.setFillColor(color.cgColor)
                            context.setStrokeColor(color.cgColor)
                            context.setLineWidth(1.0)

                            context.addPath(UIBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), cornerRadius: 2.0).cgPath)
                            context.strokePath()

                            let titlePath = CGMutablePath()
                            titlePath.addRect(bounds.offsetBy(dx: 0.0, dy: -2.0 + UIScreenPixel))
                            let titleFramesetter = CTFramesetterCreateWithAttributedString(titleString as CFAttributedString)
                            let titleFrame = CTFramesetterCreateFrame(titleFramesetter, CFRangeMake(0, titleString.length), titlePath, nil)
                            CTFrameDraw(titleFrame, context)
                        })
                    })
                case let .animation(animationContent, size, placeholderColor, themeColor, loopMode):
                    iconImage = nil
                    emojiFileId = animationContent.fileId.id
                    emojiPlaceholderColor = placeholderColor
                    emojiThemeColor = themeColor
                    emojiSize = size
                    emojiLoopMode = loopMode
                    
                    if case let .animation(previousAnimationContent, _, _, _, _) = self.component?.content {
                        if previousAnimationContent.fileId != animationContent.fileId {
                            self.emojiFileDisposable?.dispose()
                            self.emojiFileDisposable = nil
                            self.emojiFileDataPathDisposable?.dispose()
                            self.emojiFileDataPathDisposable = nil
                            
                            self.emojiFile = nil
                            self.emojiFileDataProperties = nil
                            
                            if let animationLayer = self.animationLayer {
                                self.animationLayer = nil
                                
                                if !transition.animation.isImmediate {
                                    animationLayer.animateAlpha(from: 1.0, to: 0.0, duration: 0.2, removeOnCompletion: false, completion: { [weak animationLayer] _ in
                                        animationLayer?.removeFromSuperlayer()
                                    })
                                    animationLayer.animateScale(from: 1.0, to: 0.01, duration: 0.2, removeOnCompletion: false)
                                } else {
                                    animationLayer.removeFromSuperlayer()
                                }
                            }
                            if let lottieAnimationView = self.lottieAnimationView {
                                self.lottieAnimationView = nil
                                
                                if !transition.animation.isImmediate {
                                    lottieAnimationView.layer.animateAlpha(from: 1.0, to: 0.0, duration: 0.2, removeOnCompletion: false, completion: { [weak lottieAnimationView] _ in
                                        lottieAnimationView?.removeFromSuperview()
                                    })
                                    lottieAnimationView.layer.animateScale(from: 1.0, to: 0.01, duration: 0.2, removeOnCompletion: false)
                                } else {
                                    lottieAnimationView.removeFromSuperview()
                                }
                            }
                        }
                    }
                    
                    switch animationContent {
                    case let .file(file):
                        self.emojiFile = file
                    case .customEmoji:
                        break
                    }
                }
            } else {
                iconImage = self.iconLayerImage
                if case let .animation(animationContent, size, placeholderColor, themeColor, loopMode) = component.content {
                    emojiFileId = animationContent.fileId.id
                    emojiPlaceholderColor = placeholderColor
                    emojiThemeColor = themeColor
                    emojiLoopMode = loopMode
                    emojiSize = size
                } else if case let .premium(color) = component.content {
                    iconTintColor = color
                }
            }

            // `tintsColors`: the verified badge as a layer per colour, the shape white tinted with the fill, the check white
            // on a layer of its own tinted with the foreground (a multiply colour does not reach a sublayer).
            var verifiedForeground: (image: UIImage, color: UIColor)?
            if case let .verified(fillColor, foregroundColor, sizeType) = component.content, emojiStatusVerifiedUsesLayers(component: component, foregroundColor: foregroundColor) {
                let imageNamePrefix: String
                switch sizeType {
                case .compact, .smaller:
                    imageNamePrefix = "Chat List/PeerVerifiedIcon"
                case .large:
                    imageNamePrefix = "Peer Info/VerifiedIcon"
                }
                if let background = emojiStatusWhitePart("\(imageNamePrefix)Background"), let foreground = emojiStatusWhitePart("\(imageNamePrefix)Foreground") {
                    iconImage = background
                    iconTintColor = fillColor
                    verifiedForeground = (foreground, foregroundColor)
                }
            }
            
            self.component = component
            
            var size = CGSize()
            
            if let iconImage = iconImage {
                let iconLayer: SimpleLayer
if let current = self.iconLayer {
                    iconLayer = current
                } else {
                    iconLayer = SimpleLayer()
                    self.iconLayer = iconLayer
                    self.layer.addSublayer(iconLayer)
                    
                    if !transition.animation.isImmediate {
                        iconLayer.animateAlpha(from: 0.0, to: 1.0, duration: 0.2)
                        iconLayer.animateSpring(from: 0.1 as NSNumber, to: 1.0 as NSNumber, keyPath: "transform.scale", duration: 0.5)
                    }
                }
                if self.iconLayerImage !== iconImage {
                    self.iconLayerImage = iconImage
                    iconLayer.contents = iconImage.cgImage
                }
                
                if let iconTintColor {
                    // `tintsColors`: a layer without a tint yet takes its colour at once, not from white (a multiply colour
                    // reads white until set, so this is kept as state).
                    (component.tintsColors && !self.iconLayerHasTint ? .immediate : transition).setTintColor(layer: iconLayer, color: iconTintColor)
                    self.iconLayerHasTint = true
                } else {
                    if component.tintsColors {
                        iconLayer.removeAnimation(forKey: "contentsMultiplyColor")
                    }
                    iconLayer.layerTintColor = nil
                    self.iconLayerHasTint = false
                }
                
                var useFit = false
                switch component.content {
                case .text:
                    useFit = true
                case .verified(_, _, sizeType: .compact):
                    useFit = true
                default:
                    break
                }
                if useFit {
                    size = CGSize(width: iconImage.size.width, height: availableSize.height)
                    iconLayer.frame = CGRect(origin: CGPoint(x: floor((size.width - iconImage.size.width) / 2.0), y: floor((size.height - iconImage.size.height) / 2.0)), size: iconImage.size)
                } else {
                    size = iconImage.size.aspectFilled(availableSize)
                    iconLayer.frame = CGRect(origin: CGPoint(), size: size)
                }

                if let verifiedForeground {
                    let foregroundLayer: SimpleLayer
                    let foregroundLayerIsNew = self.iconForegroundLayer == nil
                    if let current = self.iconForegroundLayer {
                        foregroundLayer = current
                    } else {
                        foregroundLayer = SimpleLayer()
                        self.iconForegroundLayer = foregroundLayer
                        iconLayer.addSublayer(foregroundLayer)
                    }
                    if self.iconForegroundImage !== verifiedForeground.image {
                        self.iconForegroundImage = verifiedForeground.image
                        foregroundLayer.contents = verifiedForeground.image.cgImage
                    }
                    (foregroundLayerIsNew ? .immediate : transition).setTintColor(layer: foregroundLayer, color: verifiedForeground.color)
                    foregroundLayer.frame = CGRect(origin: CGPoint(), size: iconLayer.bounds.size)
                } else if let foregroundLayer = self.iconForegroundLayer {
                    self.iconForegroundLayer = nil
                    self.iconForegroundImage = nil
                    foregroundLayer.removeFromSuperlayer()
                }
            } else {
                self.iconForegroundLayer = nil
                self.iconForegroundImage = nil
                self.iconLayerHasTint = false
                if let iconLayer = self.iconLayer {
                    self.iconLayer = nil
                    
                    if !transition.animation.isImmediate {
                        iconLayer.animateAlpha(from: 1.0, to: 0.0, duration: 0.2, removeOnCompletion: false, completion: { [weak iconLayer] _ in
                            iconLayer?.removeFromSuperlayer()
                        })
                        iconLayer.animateScale(from: 1.0, to: 0.01, duration: 0.2, removeOnCompletion: false)
                    } else {
                        iconLayer.removeFromSuperlayer()
                    }
                }
                self.iconLayerImage = nil
            }
            
            let emojiFileUpdated = component.emojiFileUpdated
            if let emojiFileId = emojiFileId, let emojiPlaceholderColor = emojiPlaceholderColor, let emojiLoopMode = emojiLoopMode {
                size = availableSize
                
                if let emojiFile = self.emojiFile {
                    self.emojiFileDisposable?.dispose()
                    self.emojiFileDisposable = nil
                    self.emojiFileDataPathDisposable?.dispose()
                    self.emojiFileDataPathDisposable = nil
                    
                    let animationLayer: InlineStickerItemLayer
                    if let current = self.animationLayer {
                        animationLayer = current
                    } else {
                        let loopCount: Int?
                        switch emojiLoopMode {
                        case .forever:
                            loopCount = nil
                        case let .count(value):
                            loopCount = value
                        }
                        animationLayer = InlineStickerItemLayer(
                            context: .custom(InlineStickerItemLayer.Context.Custom(
                                postbox: component.postbox,
                                energyUsageSettings: {
                                    return component.energyUsageSettings
                                },
                                resolveInlineStickers: { fileIds in
                                    return component.resolveInlineStickers(fileIds)
                                }
                            )),
                            userLocation: .other,
                            attemptSynchronousLoad: false,
                            emoji: ChatTextInputTextCustomEmojiAttribute(interactivelySelectedFromPackId: nil, fileId: emojiFile.fileId.id, file: emojiFile),
                            file: emojiFile,
                            cache: component.animationCache,
                            renderer: component.animationRenderer,
                            unique: !component.useSharedAnimation,
                            placeholderColor: emojiPlaceholderColor,
                            pointSize: emojiSize,
                            loopCount: loopCount
                        )
                        self.animationLayer = animationLayer
                        self.layer.addSublayer(animationLayer)
                        
                        if !transition.animation.isImmediate {
                            animationLayer.animateAlpha(from: 0.0, to: 1.0, duration: 0.2)
                            animationLayer.animateSpring(from: 0.1 as NSNumber, to: 1.0 as NSNumber, keyPath: "transform.scale", duration: 0.5)
                        }
                    }
                    
                    var accentTint = false
                    if let _ = emojiThemeColor {
                        if emojiFile.isCustomTemplateEmoji {
                            accentTint = true
                        }
                        for attribute in emojiFile.attributes {
                            if case let .CustomEmoji(_, _, _, packReference) = attribute {
                                switch packReference {
                                case let .id(id, _):
                                    if id == 773947703670341676 || id == 2964141614563343 {
                                        accentTint = true
                                    }
                                default:
                                    break
                                }
                            }
                        }
                    }
                    
                    if accentTint {
                        animationLayer.updateTintColor(contentTintColor: emojiThemeColor, dynamicColor: emojiThemeColor, transition: transition)
                    } else {
                        animationLayer.updateTintColor(contentTintColor: nil, dynamicColor: nil, transition: transition)
                    }
                    
                    animationLayer.frame = CGRect(origin: CGPoint(), size: size)
                    animationLayer.isVisibleForAnimations = component.isVisibleForAnimations
                } else {
                    if self.emojiFileDisposable == nil {
                        self.emojiFileDisposable = (component.resolveInlineStickers([emojiFileId])
                        |> deliverOnMainQueue).start(next: { [weak self] result in
                            guard let strongSelf = self else {
                                return
                            }
                            strongSelf.emojiFile = result[emojiFileId]
                            strongSelf.emojiFileDataProperties = nil
                            strongSelf.state?.updated(transition: transition)
                            
                            emojiFileUpdated?(result[emojiFileId])
                        })
                    }
                }
            } else {
                if let _ = self.emojiFile {
                    self.emojiFile = nil
                    self.emojiFileDataProperties = nil
                    emojiFileUpdated?(nil)
                }
                
                self.emojiFileDisposable?.dispose()
                self.emojiFileDisposable = nil
                self.emojiFileDataPathDisposable?.dispose()
                self.emojiFileDataPathDisposable = nil
                
                if let animationLayer = self.animationLayer {
                    self.animationLayer = nil
                    
                    if !transition.animation.isImmediate {
                        animationLayer.animateAlpha(from: 1.0, to: 0.0, duration: 0.2, removeOnCompletion: false, completion: { [weak animationLayer] _ in
                            animationLayer?.removeFromSuperlayer()
                        })
                        animationLayer.animateScale(from: 1.0, to: 0.01, duration: 0.2, removeOnCompletion: false)
                    } else {
                        animationLayer.removeFromSuperlayer()
                    }
                }
                if let lottieAnimationView = self.lottieAnimationView {
                    self.lottieAnimationView = nil
                    
                    if !transition.animation.isImmediate {
                        lottieAnimationView.layer.animateAlpha(from: 1.0, to: 0.0, duration: 0.2, removeOnCompletion: false, completion: { [weak lottieAnimationView] _ in
                            lottieAnimationView?.removeFromSuperview()
                        })
                        lottieAnimationView.layer.animateScale(from: 1.0, to: 0.01, duration: 0.2, removeOnCompletion: false)
                    } else {
                        lottieAnimationView.removeFromSuperview()
                    }
                }
            }
            
            return size
        }
    }

    public func makeView() -> View {
        return View(frame: CGRect())
    }
    
    public func update(view: View, availableSize: CGSize, state: EmptyComponentState, environment: Environment<EnvironmentType>, transition: ComponentTransition) -> CGSize {
        return view.update(component: self, availableSize: availableSize, state: state, environment: environment, transition: transition)
    }
}

public func topicIconColors(for color: Int32) -> ([UInt32], [UInt32]) {
    let topicColors: [Int32: ([UInt32], [UInt32])] = [
        0x6FB9F0: ([0x6FB9F0, 0x0261E4], [0x026CB5, 0x064BB7]),
        0xFFD67E: ([0xFFD67E, 0xFC8601], [0xDA9400, 0xFA5F00]),
        0xCB86DB: ([0xCB86DB, 0x9338AF], [0x812E98, 0x6F2B87]),
        0x8EEE98: ([0x8EEE98, 0x02B504], [0x02A01B, 0x009716]),
        0xFF93B2: ([0xFF93B2, 0xE23264], [0xFC447A, 0xC80C46]),
        0xFB6F5F: ([0xFB6F5F, 0xD72615], [0xDC1908, 0xB61506])
    ]
    
    return topicColors[color] ?? ([0x6FB9F0, 0x0261E4], [0x026CB5, 0x064BB7])
}

public final class StarsEffectLayer: SimpleLayer {
    private let emitterLayer = CAEmitterLayer()
    
    public override init() {
        super.init()
        
        self.addSublayer(self.emitterLayer)
    }
    
    override init(layer: Any) {
        super.init(layer: layer)
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    private func setup(color: UIColor, size: CGSize) {
        let emitter = CAEmitterCell()
        emitter.name = "emitter"
        emitter.contents = UIImage(bundleImageName: "Premium/Stars/Particle")?.cgImage
        emitter.birthRate = 8.0
        emitter.lifetime = 2.0
        emitter.velocity = 0.1
        emitter.scale = (size.width / 32.0) * 0.12
        emitter.scaleRange = 0.02
        emitter.alphaRange = 0.1
        emitter.emissionRange = .pi * 2.0
        
        let staticColors: [Any] = [
            color.withAlphaComponent(0.0).cgColor,
            color.withAlphaComponent(0.58).cgColor,
            color.withAlphaComponent(0.58).cgColor,
            color.withAlphaComponent(0.0).cgColor
        ]
        let staticColorBehavior = CAEmitterCell.createEmitterBehavior(type: "colorOverLife")
        staticColorBehavior.setValue(staticColors, forKey: "colors")
        emitter.setValue([staticColorBehavior], forKey: "emitterBehaviors")
        self.emitterLayer.emitterCells = [emitter]
    }
    
    public func update(color: UIColor, size: CGSize) {
        if self.emitterLayer.emitterCells == nil {
            self.setup(color: color, size: size)
        }
        self.emitterLayer.seed = UInt32.random(in: .min ..< .max)
        self.emitterLayer.emitterShape = .circle
        self.emitterLayer.emitterSize = size
        self.emitterLayer.emitterMode = .surface
        self.emitterLayer.frame = CGRect(origin: .zero, size: size)
        self.emitterLayer.emitterPosition = CGPoint(x: size.width / 2.0, y: size.height / 2.0)
    }
}

// PearGram's immutable, bundled verification artwork (original static TGS paths).
// The server still owns the file ID and can revoke it; this never grants a mark.
private enum PearGramBundledBadge {
    private static let artwork: [Int64: UIImage] = {
        var images: [Int64: UIImage] = [:]
        for id in [Int64(6931745268123697241), Int64(6931745268123697242), Int64(6931745268123697243)] {
            if let image = render(id) { images[id] = image }
        }
        return images
    }()
    static func image(fileId: Int64) -> UIImage? {
        switch fileId {
        case 6931745268123697211: return artwork[6931745268123697241]
        case 6931745268123697212: return artwork[6931745268123697242]
        default: return artwork[fileId]
        }
    }
    private static func render(_ id: Int64) -> UIImage? {
        let path = UIBezierPath()
        let color: UIColor
        switch id {
        case 6931745268123697243:
            color = UIColor(red: 0.0, green: 0.486, blue: 1.0, alpha: 1.0)
            path.move(to: CGPoint(x: 234.58909, y: 23.27273))
            path.addCurve(to: CGPoint(x: 277.41091, y: 23.27273), controlPoint1: CGPoint(x: 248.86303, y: 9.30909), controlPoint2: CGPoint(x: 263.13697, y: 9.30909))
            path.addCurve(to: CGPoint(x: 337.92, y: 83.78182), controlPoint1: CGPoint(x: 277.41091, y: 23.27273), controlPoint2: CGPoint(x: 337.92, y: 83.78182))
            path.addCurve(to: CGPoint(x: 408.43636, y: 83.78182), controlPoint1: CGPoint(x: 337.92, y: 83.78182), controlPoint2: CGPoint(x: 408.43636, y: 83.78182))
            path.addCurve(to: CGPoint(x: 428.21818, y: 103.56364), controlPoint1: CGPoint(x: 421.62424, y: 83.78182), controlPoint2: CGPoint(x: 428.21818, y: 90.37576))
            path.addCurve(to: CGPoint(x: 428.21818, y: 174.08), controlPoint1: CGPoint(x: 428.21818, y: 103.56364), controlPoint2: CGPoint(x: 428.21818, y: 174.08))
            path.addCurve(to: CGPoint(x: 488.72727, y: 234.58909), controlPoint1: CGPoint(x: 428.21818, y: 174.08), controlPoint2: CGPoint(x: 488.72727, y: 234.58909))
            path.addCurve(to: CGPoint(x: 488.72727, y: 277.41091), controlPoint1: CGPoint(x: 502.69091, y: 248.86303), controlPoint2: CGPoint(x: 502.69091, y: 263.13697))
            path.addCurve(to: CGPoint(x: 428.21818, y: 337.92), controlPoint1: CGPoint(x: 488.72727, y: 277.41091), controlPoint2: CGPoint(x: 428.21818, y: 337.92))
            path.addCurve(to: CGPoint(x: 428.21818, y: 408.43636), controlPoint1: CGPoint(x: 428.21818, y: 337.92), controlPoint2: CGPoint(x: 428.21818, y: 408.43636))
            path.addCurve(to: CGPoint(x: 408.43636, y: 428.21818), controlPoint1: CGPoint(x: 428.21818, y: 421.62424), controlPoint2: CGPoint(x: 421.62424, y: 428.21818))
            path.addCurve(to: CGPoint(x: 337.92, y: 428.21818), controlPoint1: CGPoint(x: 408.43636, y: 428.21818), controlPoint2: CGPoint(x: 337.92, y: 428.21818))
            path.addCurve(to: CGPoint(x: 277.41091, y: 488.72727), controlPoint1: CGPoint(x: 337.92, y: 428.21818), controlPoint2: CGPoint(x: 277.41091, y: 488.72727))
            path.addCurve(to: CGPoint(x: 234.58909, y: 488.72727), controlPoint1: CGPoint(x: 263.13697, y: 502.69091), controlPoint2: CGPoint(x: 248.86303, y: 502.69091))
            path.addCurve(to: CGPoint(x: 174.08, y: 428.21818), controlPoint1: CGPoint(x: 234.58909, y: 488.72727), controlPoint2: CGPoint(x: 174.08, y: 428.21818))
            path.addCurve(to: CGPoint(x: 103.56364, y: 428.21818), controlPoint1: CGPoint(x: 174.08, y: 428.21818), controlPoint2: CGPoint(x: 103.56364, y: 428.21818))
            path.addCurve(to: CGPoint(x: 83.78182, y: 408.43636), controlPoint1: CGPoint(x: 90.37576, y: 428.21818), controlPoint2: CGPoint(x: 83.78182, y: 421.62424))
            path.addCurve(to: CGPoint(x: 83.78182, y: 337.92), controlPoint1: CGPoint(x: 83.78182, y: 408.43636), controlPoint2: CGPoint(x: 83.78182, y: 337.92))
            path.addCurve(to: CGPoint(x: 23.27273, y: 277.41091), controlPoint1: CGPoint(x: 83.78182, y: 337.92), controlPoint2: CGPoint(x: 23.27273, y: 277.41091))
            path.addCurve(to: CGPoint(x: 23.27273, y: 234.58909), controlPoint1: CGPoint(x: 9.30909, y: 263.13697), controlPoint2: CGPoint(x: 9.30909, y: 248.86303))
            path.addCurve(to: CGPoint(x: 83.78182, y: 174.08), controlPoint1: CGPoint(x: 23.27273, y: 234.58909), controlPoint2: CGPoint(x: 83.78182, y: 174.08))
            path.addCurve(to: CGPoint(x: 83.78182, y: 103.56364), controlPoint1: CGPoint(x: 83.78182, y: 174.08), controlPoint2: CGPoint(x: 83.78182, y: 103.56364))
            path.addCurve(to: CGPoint(x: 103.56364, y: 83.78182), controlPoint1: CGPoint(x: 83.78182, y: 90.37576), controlPoint2: CGPoint(x: 90.37576, y: 83.78182))
            path.addCurve(to: CGPoint(x: 174.08, y: 83.78182), controlPoint1: CGPoint(x: 103.56364, y: 83.78182), controlPoint2: CGPoint(x: 174.08, y: 83.78182))
            path.addCurve(to: CGPoint(x: 234.58909, y: 23.27273), controlPoint1: CGPoint(x: 174.08, y: 83.78182), controlPoint2: CGPoint(x: 234.58909, y: 23.27273))
            path.close()
            path.move(to: CGPoint(x: 128.46545, y: 277.64364))
            path.addCurve(to: CGPoint(x: 167.33091, y: 289.74545), controlPoint1: CGPoint(x: 128.46545, y: 277.64364), controlPoint2: CGPoint(x: 167.33091, y: 289.74545))
            path.addCurve(to: CGPoint(x: 183.62182, y: 288.11636), controlPoint1: CGPoint(x: 173.07152, y: 291.76242), controlPoint2: CGPoint(x: 178.50182, y: 291.21939))
            path.addCurve(to: CGPoint(x: 290.21091, y: 223.41818), controlPoint1: CGPoint(x: 183.62182, y: 288.11636), controlPoint2: CGPoint(x: 290.21091, y: 223.41818))
            path.addCurve(to: CGPoint(x: 294.16727, y: 225.28), controlPoint1: CGPoint(x: 296.72727, y: 220.78061), controlPoint2: CGPoint(x: 298.04606, y: 221.40121))
            path.addCurve(to: CGPoint(x: 223.41818, y: 290.21091), controlPoint1: CGPoint(x: 294.16727, y: 225.28), controlPoint2: CGPoint(x: 223.41818, y: 290.21091))
            path.addCurve(to: CGPoint(x: 221.09091, y: 300.91636), controlPoint1: CGPoint(x: 218.45333, y: 294.86545), controlPoint2: CGPoint(x: 217.67758, y: 298.43394))
            path.addCurve(to: CGPoint(x: 305.33818, y: 361.19273), controlPoint1: CGPoint(x: 221.09091, y: 300.91636), controlPoint2: CGPoint(x: 305.33818, y: 361.19273))
            path.addCurve(to: CGPoint(x: 324.18909, y: 352.58182), controlPoint1: CGPoint(x: 315.88848, y: 368.64), controlPoint2: CGPoint(x: 322.17212, y: 365.7697))
            path.addCurve(to: CGPoint(x: 347.92727, y: 187.34545), controlPoint1: CGPoint(x: 324.18909, y: 352.58182), controlPoint2: CGPoint(x: 347.92727, y: 187.34545))
            path.addCurve(to: CGPoint(x: 330.24, y: 174.08), controlPoint1: CGPoint(x: 350.72, y: 171.98545), controlPoint2: CGPoint(x: 344.82424, y: 167.56364))
            path.addCurve(to: CGPoint(x: 128.46545, y: 264.84364), controlPoint1: CGPoint(x: 330.24, y: 174.08), controlPoint2: CGPoint(x: 128.46545, y: 264.84364))
            path.addCurve(to: CGPoint(x: 128.46545, y: 277.64364), controlPoint1: CGPoint(x: 120.24242, y: 269.96364), controlPoint2: CGPoint(x: 120.24242, y: 274.2303))
            path.close()
        case 6931745268123697212, 6931745268123697242:
            color = UIColor(red: 0.0, green: 0.48, blue: 1.0, alpha: 1.0)
            path.move(to: CGPoint(x: 231.09818, y: 28.39273))
            path.addCurve(to: CGPoint(x: 280.90182, y: 28.39273), controlPoint1: CGPoint(x: 247.69939, y: 12.87758), controlPoint2: CGPoint(x: 264.30061, y: 12.87758))
            path.addCurve(to: CGPoint(x: 321.39636, y: 68.88727), controlPoint1: CGPoint(x: 280.90182, y: 28.39273), controlPoint2: CGPoint(x: 321.39636, y: 68.88727))
            path.addCurve(to: CGPoint(x: 343.97091, y: 77.96364), controlPoint1: CGPoint(x: 327.44727, y: 74.93818), controlPoint2: CGPoint(x: 334.97212, y: 77.96364))
            path.addCurve(to: CGPoint(x: 400.29091, y: 77.96364), controlPoint1: CGPoint(x: 343.97091, y: 77.96364), controlPoint2: CGPoint(x: 400.29091, y: 77.96364))
            path.addCurve(to: CGPoint(x: 434.03636, y: 111.70909), controlPoint1: CGPoint(x: 422.78788, y: 77.96364), controlPoint2: CGPoint(x: 434.03636, y: 89.21212))
            path.addCurve(to: CGPoint(x: 434.03636, y: 168.02909), controlPoint1: CGPoint(x: 434.03636, y: 111.70909), controlPoint2: CGPoint(x: 434.03636, y: 168.02909))
            path.addCurve(to: CGPoint(x: 443.11273, y: 190.60364), controlPoint1: CGPoint(x: 434.03636, y: 177.02788), controlPoint2: CGPoint(x: 437.06182, y: 184.55273))
            path.addCurve(to: CGPoint(x: 483.60727, y: 231.09818), controlPoint1: CGPoint(x: 443.11273, y: 190.60364), controlPoint2: CGPoint(x: 483.60727, y: 231.09818))
            path.addCurve(to: CGPoint(x: 483.60727, y: 280.90182), controlPoint1: CGPoint(x: 499.12242, y: 247.69939), controlPoint2: CGPoint(x: 499.12242, y: 264.30061))
            path.addCurve(to: CGPoint(x: 443.11273, y: 321.39636), controlPoint1: CGPoint(x: 483.60727, y: 280.90182), controlPoint2: CGPoint(x: 443.11273, y: 321.39636))
            path.addCurve(to: CGPoint(x: 434.03636, y: 343.97091), controlPoint1: CGPoint(x: 437.06182, y: 327.44727), controlPoint2: CGPoint(x: 434.03636, y: 334.97212))
            path.addCurve(to: CGPoint(x: 434.03636, y: 400.29091), controlPoint1: CGPoint(x: 434.03636, y: 343.97091), controlPoint2: CGPoint(x: 434.03636, y: 400.29091))
            path.addCurve(to: CGPoint(x: 400.29091, y: 434.03636), controlPoint1: CGPoint(x: 434.03636, y: 422.78788), controlPoint2: CGPoint(x: 422.78788, y: 434.03636))
            path.addCurve(to: CGPoint(x: 343.97091, y: 434.03636), controlPoint1: CGPoint(x: 400.29091, y: 434.03636), controlPoint2: CGPoint(x: 343.97091, y: 434.03636))
            path.addCurve(to: CGPoint(x: 321.39636, y: 443.11273), controlPoint1: CGPoint(x: 334.97212, y: 434.03636), controlPoint2: CGPoint(x: 327.44727, y: 437.06182))
            path.addCurve(to: CGPoint(x: 280.90182, y: 483.60727), controlPoint1: CGPoint(x: 321.39636, y: 443.11273), controlPoint2: CGPoint(x: 280.90182, y: 483.60727))
            path.addCurve(to: CGPoint(x: 231.09818, y: 483.60727), controlPoint1: CGPoint(x: 264.30061, y: 499.12242), controlPoint2: CGPoint(x: 247.69939, y: 499.12242))
            path.addCurve(to: CGPoint(x: 190.60364, y: 443.11273), controlPoint1: CGPoint(x: 231.09818, y: 483.60727), controlPoint2: CGPoint(x: 190.60364, y: 443.11273))
            path.addCurve(to: CGPoint(x: 168.02909, y: 434.03636), controlPoint1: CGPoint(x: 184.55273, y: 437.06182), controlPoint2: CGPoint(x: 177.02788, y: 434.03636))
            path.addCurve(to: CGPoint(x: 111.70909, y: 434.03636), controlPoint1: CGPoint(x: 168.02909, y: 434.03636), controlPoint2: CGPoint(x: 111.70909, y: 434.03636))
            path.addCurve(to: CGPoint(x: 77.96364, y: 400.29091), controlPoint1: CGPoint(x: 89.21212, y: 434.03636), controlPoint2: CGPoint(x: 77.96364, y: 422.78788))
            path.addCurve(to: CGPoint(x: 77.96364, y: 343.97091), controlPoint1: CGPoint(x: 77.96364, y: 400.29091), controlPoint2: CGPoint(x: 77.96364, y: 343.97091))
            path.addCurve(to: CGPoint(x: 68.88727, y: 321.39636), controlPoint1: CGPoint(x: 77.96364, y: 334.97212), controlPoint2: CGPoint(x: 74.93818, y: 327.44727))
            path.addCurve(to: CGPoint(x: 28.39273, y: 280.90182), controlPoint1: CGPoint(x: 68.88727, y: 321.39636), controlPoint2: CGPoint(x: 28.39273, y: 280.90182))
            path.addCurve(to: CGPoint(x: 28.39273, y: 231.09818), controlPoint1: CGPoint(x: 12.87758, y: 264.30061), controlPoint2: CGPoint(x: 12.87758, y: 247.69939))
            path.addCurve(to: CGPoint(x: 68.88727, y: 190.60364), controlPoint1: CGPoint(x: 28.39273, y: 231.09818), controlPoint2: CGPoint(x: 68.88727, y: 190.60364))
            path.addCurve(to: CGPoint(x: 77.96364, y: 168.02909), controlPoint1: CGPoint(x: 74.93818, y: 184.55273), controlPoint2: CGPoint(x: 77.96364, y: 177.02788))
            path.addCurve(to: CGPoint(x: 77.96364, y: 111.70909), controlPoint1: CGPoint(x: 77.96364, y: 168.02909), controlPoint2: CGPoint(x: 77.96364, y: 111.70909))
            path.addCurve(to: CGPoint(x: 111.70909, y: 77.96364), controlPoint1: CGPoint(x: 77.96364, y: 89.21212), controlPoint2: CGPoint(x: 89.21212, y: 77.96364))
            path.addCurve(to: CGPoint(x: 168.02909, y: 77.96364), controlPoint1: CGPoint(x: 111.70909, y: 77.96364), controlPoint2: CGPoint(x: 168.02909, y: 77.96364))
            path.addCurve(to: CGPoint(x: 190.60364, y: 68.88727), controlPoint1: CGPoint(x: 177.02788, y: 77.96364), controlPoint2: CGPoint(x: 184.55273, y: 74.93818))
            path.addCurve(to: CGPoint(x: 231.09818, y: 28.39273), controlPoint1: CGPoint(x: 190.60364, y: 68.88727), controlPoint2: CGPoint(x: 231.09818, y: 28.39273))
            path.close()
            path.move(to: CGPoint(x: 154.76364, y: 241.80364))
            path.addCurve(to: CGPoint(x: 154.76364, y: 270.19636), controlPoint1: CGPoint(x: 139.24848, y: 251.26788), controlPoint2: CGPoint(x: 139.24848, y: 260.73212))
            path.addCurve(to: CGPoint(x: 241.80364, y: 357.23636), controlPoint1: CGPoint(x: 214.80727, y: 284.62545), controlPoint2: CGPoint(x: 227.37455, y: 297.19273))
            path.addCurve(to: CGPoint(x: 270.19636, y: 357.23636), controlPoint1: CGPoint(x: 251.26788, y: 372.75152), controlPoint2: CGPoint(x: 260.73212, y: 372.75152))
            path.addCurve(to: CGPoint(x: 357.23636, y: 270.19636), controlPoint1: CGPoint(x: 284.62545, y: 297.19273), controlPoint2: CGPoint(x: 297.19273, y: 284.62545))
            path.addCurve(to: CGPoint(x: 357.23636, y: 241.80364), controlPoint1: CGPoint(x: 372.75152, y: 260.73212), controlPoint2: CGPoint(x: 372.75152, y: 251.26788))
            path.addCurve(to: CGPoint(x: 270.19636, y: 154.76364), controlPoint1: CGPoint(x: 297.19273, y: 227.37455), controlPoint2: CGPoint(x: 284.62545, y: 214.80727))
            path.addCurve(to: CGPoint(x: 241.80364, y: 154.76364), controlPoint1: CGPoint(x: 260.73212, y: 139.24848), controlPoint2: CGPoint(x: 251.26788, y: 139.24848))
            path.addCurve(to: CGPoint(x: 154.76364, y: 241.80364), controlPoint1: CGPoint(x: 227.37455, y: 214.80727), controlPoint2: CGPoint(x: 214.80727, y: 227.37455))
            path.close()
        case 6931745268123697211, 6931745268123697241:
            color = UIColor(red: 0.0, green: 0.48, blue: 1.0, alpha: 1.0)
            path.move(to: CGPoint(x: 231.09818, y: 28.39273))
            path.addCurve(to: CGPoint(x: 280.90182, y: 28.39273), controlPoint1: CGPoint(x: 247.69939, y: 12.87758), controlPoint2: CGPoint(x: 264.30061, y: 12.87758))
            path.addCurve(to: CGPoint(x: 321.39636, y: 68.88727), controlPoint1: CGPoint(x: 280.90182, y: 28.39273), controlPoint2: CGPoint(x: 321.39636, y: 68.88727))
            path.addCurve(to: CGPoint(x: 343.97091, y: 77.96364), controlPoint1: CGPoint(x: 327.44727, y: 74.93818), controlPoint2: CGPoint(x: 334.97212, y: 77.96364))
            path.addCurve(to: CGPoint(x: 400.29091, y: 77.96364), controlPoint1: CGPoint(x: 343.97091, y: 77.96364), controlPoint2: CGPoint(x: 400.29091, y: 77.96364))
            path.addCurve(to: CGPoint(x: 434.03636, y: 111.70909), controlPoint1: CGPoint(x: 422.78788, y: 77.96364), controlPoint2: CGPoint(x: 434.03636, y: 89.21212))
            path.addCurve(to: CGPoint(x: 434.03636, y: 168.02909), controlPoint1: CGPoint(x: 434.03636, y: 111.70909), controlPoint2: CGPoint(x: 434.03636, y: 168.02909))
            path.addCurve(to: CGPoint(x: 443.11273, y: 190.60364), controlPoint1: CGPoint(x: 434.03636, y: 177.02788), controlPoint2: CGPoint(x: 437.06182, y: 184.55273))
            path.addCurve(to: CGPoint(x: 483.60727, y: 231.09818), controlPoint1: CGPoint(x: 443.11273, y: 190.60364), controlPoint2: CGPoint(x: 483.60727, y: 231.09818))
            path.addCurve(to: CGPoint(x: 483.60727, y: 280.90182), controlPoint1: CGPoint(x: 499.12242, y: 247.69939), controlPoint2: CGPoint(x: 499.12242, y: 264.30061))
            path.addCurve(to: CGPoint(x: 443.11273, y: 321.39636), controlPoint1: CGPoint(x: 483.60727, y: 280.90182), controlPoint2: CGPoint(x: 443.11273, y: 321.39636))
            path.addCurve(to: CGPoint(x: 434.03636, y: 343.97091), controlPoint1: CGPoint(x: 437.06182, y: 327.44727), controlPoint2: CGPoint(x: 434.03636, y: 334.97212))
            path.addCurve(to: CGPoint(x: 434.03636, y: 400.29091), controlPoint1: CGPoint(x: 434.03636, y: 343.97091), controlPoint2: CGPoint(x: 434.03636, y: 400.29091))
            path.addCurve(to: CGPoint(x: 400.29091, y: 434.03636), controlPoint1: CGPoint(x: 434.03636, y: 422.78788), controlPoint2: CGPoint(x: 422.78788, y: 434.03636))
            path.addCurve(to: CGPoint(x: 343.97091, y: 434.03636), controlPoint1: CGPoint(x: 400.29091, y: 434.03636), controlPoint2: CGPoint(x: 343.97091, y: 434.03636))
            path.addCurve(to: CGPoint(x: 321.39636, y: 443.11273), controlPoint1: CGPoint(x: 334.97212, y: 434.03636), controlPoint2: CGPoint(x: 327.44727, y: 437.06182))
            path.addCurve(to: CGPoint(x: 280.90182, y: 483.60727), controlPoint1: CGPoint(x: 321.39636, y: 443.11273), controlPoint2: CGPoint(x: 280.90182, y: 483.60727))
            path.addCurve(to: CGPoint(x: 231.09818, y: 483.60727), controlPoint1: CGPoint(x: 264.30061, y: 499.12242), controlPoint2: CGPoint(x: 247.69939, y: 499.12242))
            path.addCurve(to: CGPoint(x: 190.60364, y: 443.11273), controlPoint1: CGPoint(x: 231.09818, y: 483.60727), controlPoint2: CGPoint(x: 190.60364, y: 443.11273))
            path.addCurve(to: CGPoint(x: 168.02909, y: 434.03636), controlPoint1: CGPoint(x: 184.55273, y: 437.06182), controlPoint2: CGPoint(x: 177.02788, y: 434.03636))
            path.addCurve(to: CGPoint(x: 111.70909, y: 434.03636), controlPoint1: CGPoint(x: 168.02909, y: 434.03636), controlPoint2: CGPoint(x: 111.70909, y: 434.03636))
            path.addCurve(to: CGPoint(x: 77.96364, y: 400.29091), controlPoint1: CGPoint(x: 89.21212, y: 434.03636), controlPoint2: CGPoint(x: 77.96364, y: 422.78788))
            path.addCurve(to: CGPoint(x: 77.96364, y: 343.97091), controlPoint1: CGPoint(x: 77.96364, y: 400.29091), controlPoint2: CGPoint(x: 77.96364, y: 343.97091))
            path.addCurve(to: CGPoint(x: 68.88727, y: 321.39636), controlPoint1: CGPoint(x: 77.96364, y: 334.97212), controlPoint2: CGPoint(x: 74.93818, y: 327.44727))
            path.addCurve(to: CGPoint(x: 28.39273, y: 280.90182), controlPoint1: CGPoint(x: 68.88727, y: 321.39636), controlPoint2: CGPoint(x: 28.39273, y: 280.90182))
            path.addCurve(to: CGPoint(x: 28.39273, y: 231.09818), controlPoint1: CGPoint(x: 12.87758, y: 264.30061), controlPoint2: CGPoint(x: 12.87758, y: 247.69939))
            path.addCurve(to: CGPoint(x: 68.88727, y: 190.60364), controlPoint1: CGPoint(x: 28.39273, y: 231.09818), controlPoint2: CGPoint(x: 68.88727, y: 190.60364))
            path.addCurve(to: CGPoint(x: 77.96364, y: 168.02909), controlPoint1: CGPoint(x: 74.93818, y: 184.55273), controlPoint2: CGPoint(x: 77.96364, y: 177.02788))
            path.addCurve(to: CGPoint(x: 77.96364, y: 111.70909), controlPoint1: CGPoint(x: 77.96364, y: 168.02909), controlPoint2: CGPoint(x: 77.96364, y: 111.70909))
            path.addCurve(to: CGPoint(x: 111.70909, y: 77.96364), controlPoint1: CGPoint(x: 77.96364, y: 89.21212), controlPoint2: CGPoint(x: 89.21212, y: 77.96364))
            path.addCurve(to: CGPoint(x: 168.02909, y: 77.96364), controlPoint1: CGPoint(x: 111.70909, y: 77.96364), controlPoint2: CGPoint(x: 168.02909, y: 77.96364))
            path.addCurve(to: CGPoint(x: 190.60364, y: 68.88727), controlPoint1: CGPoint(x: 177.02788, y: 77.96364), controlPoint2: CGPoint(x: 184.55273, y: 74.93818))
            path.addCurve(to: CGPoint(x: 231.09818, y: 28.39273), controlPoint1: CGPoint(x: 190.60364, y: 68.88727), controlPoint2: CGPoint(x: 231.09818, y: 28.39273))
            path.close()
            path.move(to: CGPoint(x: 186.18182, y: 344.43636))
            path.addCurve(to: CGPoint(x: 325.81818, y: 344.43636), controlPoint1: CGPoint(x: 186.18182, y: 344.43636), controlPoint2: CGPoint(x: 325.81818, y: 344.43636))
            path.addCurve(to: CGPoint(x: 339.78182, y: 335.12727), controlPoint1: CGPoint(x: 333.57576, y: 344.43636), controlPoint2: CGPoint(x: 338.2303, y: 341.33333))
            path.addCurve(to: CGPoint(x: 364.21818, y: 210.61818), controlPoint1: CGPoint(x: 339.78182, y: 335.12727), controlPoint2: CGPoint(x: 364.21818, y: 210.61818))
            path.addCurve(to: CGPoint(x: 337.45455, y: 196.65455), controlPoint1: CGPoint(x: 368.09697, y: 189.67273), controlPoint2: CGPoint(x: 359.17576, y: 185.01818))
            path.addCurve(to: CGPoint(x: 295.56364, y: 223.41818), controlPoint1: CGPoint(x: 337.45455, y: 196.65455), controlPoint2: CGPoint(x: 295.56364, y: 223.41818))
            path.addCurve(to: CGPoint(x: 272.29091, y: 174.54545), controlPoint1: CGPoint(x: 295.56364, y: 223.41818), controlPoint2: CGPoint(x: 272.29091, y: 174.54545))
            path.addCurve(to: CGPoint(x: 239.70909, y: 174.54545), controlPoint1: CGPoint(x: 261.4303, y: 156.70303), controlPoint2: CGPoint(x: 250.5697, y: 156.70303))
            path.addCurve(to: CGPoint(x: 216.43636, y: 223.41818), controlPoint1: CGPoint(x: 239.70909, y: 174.54545), controlPoint2: CGPoint(x: 216.43636, y: 223.41818))
            path.addCurve(to: CGPoint(x: 174.54545, y: 196.65455), controlPoint1: CGPoint(x: 216.43636, y: 223.41818), controlPoint2: CGPoint(x: 174.54545, y: 196.65455))
            path.addCurve(to: CGPoint(x: 147.78182, y: 210.61818), controlPoint1: CGPoint(x: 152.82424, y: 185.01818), controlPoint2: CGPoint(x: 143.90303, y: 189.67273))
            path.addCurve(to: CGPoint(x: 172.21818, y: 335.12727), controlPoint1: CGPoint(x: 147.78182, y: 210.61818), controlPoint2: CGPoint(x: 172.21818, y: 335.12727))
            path.addCurve(to: CGPoint(x: 186.18182, y: 344.43636), controlPoint1: CGPoint(x: 173.7697, y: 341.33333), controlPoint2: CGPoint(x: 178.42424, y: 344.43636))
            path.close()
        default: return nil
        }
        path.usesEvenOddFillRule = true
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = false
        return UIGraphicsImageRenderer(size: CGSize(width: 128.0, height: 128.0), format: format).image { context in
            context.cgContext.scaleBy(x: 0.25, y: 0.25)
            color.setFill()
            path.fill()
        }
    }
}
