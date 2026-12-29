import UIKit
import QuartzCore
import simd
import CedricCore

/// The 3D picture on iPhone and iPad: one finger turns the model, two move
/// it, a pinch zooms, a double tap goes back to the start. Drawn only when
/// something changes.
final class ModelMetalView: UIView {
    override class var layerClass: AnyClass { CAMetalLayer.self }
    private var metalLayer: CAMetalLayer { layer as! CAMetalLayer }

    var renderer: ModelRenderer? { didSet { renderer?.prepare(metalLayer); layer.setNeedsDisplay() } }
    var camera = ModelCamera() { didSet { if camera != oldValue { layer.setNeedsDisplay() } } }
    /// Frames drawn (tests).
    private(set) var frames = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .systemBackground
        isMultipleTouchEnabled = true
        isAccessibilityElement = true
        accessibilityTraits = .image
        accessibilityIdentifier = "viewer.model"
        let turn = UIPanGestureRecognizer(target: self, action: #selector(turned(_:)))
        turn.maximumNumberOfTouches = 1
        turn.allowedScrollTypesMask = []
        let move = UIPanGestureRecognizer(target: self, action: #selector(moved(_:)))
        move.minimumNumberOfTouches = 2
        move.allowedScrollTypesMask = .all // a trackpad's two fingers
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched(_:)))
        let reset = UITapGestureRecognizer(target: self, action: #selector(backToStart))
        reset.numberOfTapsRequired = 2
        for g in [turn, move, pinch, reset] { g.delegate = self; addGestureRecognizer(g) }
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitDisplayScale.self]) { (v: ModelMetalView, _: UITraitCollection) in v.setNeedsLayout() }
        NotificationCenter.default.addObserver(self, selector: #selector(redraw), name: UIApplication.willEnterForegroundNotification, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    @objc private func redraw() { layer.setNeedsDisplay() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let scale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 2
        metalLayer.contentsScale = scale
        let size = CGSize(width: (bounds.width * scale).rounded(), height: (bounds.height * scale).rounded())
        if metalLayer.drawableSize != size { metalLayer.drawableSize = size }
        layer.setNeedsDisplay()
    }

    override func display(_ layer: CALayer) {
        // Drawing in the background is not allowed on iOS.
        guard let renderer, UIApplication.shared.applicationState != .background else { return }
        var r: CGFloat = 1, g: CGFloat = 1, b: CGFloat = 1
        (backgroundColor ?? .white).resolvedColor(with: traitCollection).getRed(&r, green: &g, blue: &b, alpha: nil)
        if renderer.draw(in: metalLayer, camera: camera, background: SIMD3(Float(r), Float(g), Float(b))) { frames += 1 }
    }

    @objc private func turned(_ g: UIPanGestureRecognizer) {
        let d = g.translation(in: self)
        g.setTranslation(.zero, in: self)
        camera.orbit(dx: Float(d.x), dy: Float(d.y))
    }

    @objc private func moved(_ g: UIPanGestureRecognizer) {
        let d = g.translation(in: self)
        g.setTranslation(.zero, in: self)
        camera.pan(dx: Float(d.x), dy: Float(d.y), height: Float(bounds.height), aspect: Float(bounds.width / max(bounds.height, 1)))
    }

    @objc private func pinched(_ g: UIPinchGestureRecognizer) {
        camera.magnify(by: Float(g.scale))
        g.scale = 1
    }

    @objc private func backToStart() { camera = ModelCamera() }
}

extension ModelMetalView: UIGestureRecognizerDelegate {
    /// Pinching and moving go together.
    func gestureRecognizer(_ a: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith b: UIGestureRecognizer) -> Bool {
        let both = [a, b]
        return both.contains { $0 is UIPinchGestureRecognizer } && both.contains { ($0 as? UIPanGestureRecognizer)?.minimumNumberOfTouches == 2 }
    }
}

/// An STL or 3MF file in 3D, with its size and triangle count below. Read
/// and handed to the GPU off the main thread; never written.
final class ModelViewController: UIViewController {
    let url: URL
    let modelView = ModelMetalView()
    let facts = UILabel()
    let messageLabel = UILabel()
    private let spinner = UIActivityIndicatorView(style: .large)
    private(set) var problem: String?
    /// Its size and triangles, once it is read.
    var onDetails: (([FileDetailRow]) -> Void)?
    private var job: Task<Void, Never>?

    init(url: URL) {
        self.url = url
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("not used") }
    deinit { job?.cancel() }

    func cancel() { job?.cancel() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        facts.font = .preferredFont(forTextStyle: .footnote)
        facts.textColor = .secondaryLabel
        facts.accessibilityIdentifier = "viewer.model.facts"
        messageLabel.font = .preferredFont(forTextStyle: .body)
        messageLabel.textColor = .secondaryLabel
        messageLabel.accessibilityIdentifier = "viewer.model.problem"
        for l in [facts, messageLabel] {
            l.adjustsFontForContentSizeCategory = true
            l.numberOfLines = 0
            l.textAlignment = .center
        }
        facts.setContentCompressionResistancePriority(.required, for: .vertical)
        facts.setContentHuggingPriority(.required, for: .vertical)
        spinner.startAnimating()
        for v in [modelView, facts, messageLabel, spinner] {
            v.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(v)
        }
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            modelView.topAnchor.constraint(equalTo: safe.topAnchor),
            modelView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            modelView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            modelView.bottomAnchor.constraint(equalTo: facts.topAnchor, constant: -8),
            facts.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 16),
            facts.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -16),
            facts.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -8),
            messageLabel.centerYAnchor.constraint(equalTo: safe.centerYAnchor),
            messageLabel.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 24),
            messageLabel.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -24),
            spinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: safe.centerYAnchor),
        ])
        load()
    }

    private func load() {
        let url = url
        job = Task.detached(priority: .userInitiated) { [weak self] in
            let result = Result { () -> (ModelRenderer, [String], [FileDetailRow]) in
                guard let format = ModelFormat.forModel(url: url) else { throw ModelError.damaged }
                let mesh = try ModelMesh.load(url: url, format: format, isCancelled: { Task.isCancelled })
                return (try ModelRenderer(mesh: mesh),
                        [ModelText.size(mesh), ModelText.triangles(mesh.triangleCount), ModelText.missing(mesh)].compactMap { $0 },
                        ModelText.rows(mesh, format: format, fileBytes: (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize.map(Int64.init)))
            }
            guard !Task.isCancelled else { return }
            await self?.finish(result)
        }
    }

    private func finish(_ result: Result<(ModelRenderer, [String], [FileDetailRow]), any Error>) {
        spinner.stopAnimating()
        switch result {
        case .success(let (renderer, words, rows)):
            onDetails?(rows)
            modelView.renderer = renderer
            facts.text = words.joined(separator: " · ")
            modelView.accessibilityLabel = ([url.lastPathComponent, String(localized: "3D model")] + words).joined(separator: ", ")
        case .failure(let e):
            let text = ModelText.failure(e, fileName: url.lastPathComponent)
            problem = text
            messageLabel.text = text
            modelView.isHidden = true
        }
    }
}
