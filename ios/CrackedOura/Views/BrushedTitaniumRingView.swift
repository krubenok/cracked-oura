import SceneKit
import SwiftUI
import UIKit

/// Slow-rotating 3D Brushed Titanium Oura Ring 4 rendered with SceneKit PBR materials.
struct BrushedTitaniumRingView: UIViewRepresentable {
    var size: CGFloat = 58
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase

    func makeUIView(context: Context) -> SCNView {
        let view = SCNView()
        view.backgroundColor = .clear
        view.antialiasingMode = .multisampling2X
        view.preferredFramesPerSecond = 20
        view.allowsCameraControl = false
        view.autoenablesDefaultLighting = false
        view.isUserInteractionEnabled = false

        let scene = SCNScene()
        view.scene = scene

        // Studio environment lighting map
        scene.lightingEnvironment.contents = Self.makeStudioEnvironmentImage()
        scene.lightingEnvironment.intensity = 1.45

        // Camera
        let cameraNode = SCNNode()
        cameraNode.camera = SCNCamera()
        cameraNode.camera?.fieldOfView = 32
        cameraNode.position = SCNVector3(0, 0.15, 3.85)
        cameraNode.look(at: SCNVector3(0, 0, 0))
        scene.rootNode.addChildNode(cameraNode)

        // Key + Rim directional studio lights
        let keyLight = SCNNode()
        keyLight.light = SCNLight()
        keyLight.light?.type = .directional
        keyLight.light?.intensity = 900
        keyLight.light?.color = UIColor(white: 1.0, alpha: 1.0)
        keyLight.eulerAngles = SCNVector3(-0.7, -0.6, 0)
        scene.rootNode.addChildNode(keyLight)

        let rimLight = SCNNode()
        rimLight.light = SCNLight()
        rimLight.light?.type = .directional
        rimLight.light?.intensity = 550
        rimLight.light?.color = UIColor(red: 0.90, green: 0.95, blue: 1.0, alpha: 1.0)
        rimLight.eulerAngles = SCNVector3(0.4, 2.2, 0)
        scene.rootNode.addChildNode(rimLight)

        // Turntable container (rotates slowly around vertical world Y axis)
        let turntable = SCNNode()
        scene.rootNode.addChildNode(turntable)

        // Tilted Oura Ring 4 band (25% slimmer profile)
        let ringNode = SCNNode(geometry: Self.makeOuraRingGeometry())
        ringNode.eulerAngles = SCNVector3(0.62, 0, -0.14)
        turntable.addChildNode(ringNode)

        // Calm, luxurious continuous rotation (14 seconds per full 360° turn)
        let spin = SCNAction.repeatForever(SCNAction.rotateBy(x: 0, y: .pi * 2, z: 0, duration: 14.0))
        turntable.runAction(spin)

        return view
    }

    func updateUIView(_ uiView: SCNView, context: Context) {
        uiView.scene?.isPaused = reduceMotion || phase != .active || ProcessInfo.processInfo.isLowPowerModeEnabled
    }

    static func dismantleUIView(_ uiView: SCNView, coordinator: ()) {
        uiView.scene?.isPaused = true
        uiView.scene = nil
    }

    // MARK: - Procedural Beveled Oura Ring 4 Lathe Mesh

    private static func makeOuraRingGeometry() -> SCNGeometry {
        // Slimmed-down Oura Ring 4 cross-section (radius, y)
        let profile: [(Float, Float)] = [
            (0.84, -0.22),
            (0.87, -0.17),
            (0.87,  0.17),
            (0.84,  0.22),
            (0.77,  0.24),
            (0.70,  0.21),
            (0.68,  0.15),
            (0.68, -0.15),
            (0.70, -0.21),
            (0.77, -0.24),
        ]

        let uSteps = 72
        let vSteps = profile.count

        var vertices: [SCNVector3] = []
        var normals: [SCNVector3] = []
        var uvs: [CGPoint] = []
        var indices: [UInt32] = []

        for i in 0...uSteps {
            let u = Float(i) / Float(uSteps)
            let theta = u * Float.pi * 2
            let ct = cos(theta)
            let st = sin(theta)

            for j in 0...vSteps {
                let idx = j % vSteps
                let prev = (idx - 1 + vSteps) % vSteps
                let next = (idx + 1) % vSteps
                let (r, y) = profile[idx]

                let dr = profile[next].0 - profile[prev].0
                let dy = profile[next].1 - profile[prev].1
                var nr = dy
                var ny = -dr
                let nlen = max(0.0001, sqrt(nr * nr + ny * ny))
                nr /= nlen
                ny /= nlen

                vertices.append(SCNVector3(r * ct, y, r * st))
                normals.append(SCNVector3(nr * ct, ny, nr * st))
                uvs.append(CGPoint(x: CGFloat(u * 4.0), y: CGFloat(Float(j) / Float(vSteps))))
            }
        }

        let stride = vSteps + 1
        for i in 0..<uSteps {
            for j in 0..<vSteps {
                let a = UInt32(i * stride + j)
                let b = UInt32((i + 1) * stride + j)
                let c = UInt32((i + 1) * stride + j + 1)
                let d = UInt32(i * stride + j + 1)
                indices.append(contentsOf: [a, b, c, a, c, d])
            }
        }

        let vSrc = SCNGeometrySource(vertices: vertices)
        let nSrc = SCNGeometrySource(normals: normals)
        let uvSrc = SCNGeometrySource(textureCoordinates: uvs)
        let elem = SCNGeometryElement(indices: indices, primitiveType: .triangles)

        let geom = SCNGeometry(sources: [vSrc, nSrc, uvSrc], elements: [elem])

        let mat = SCNMaterial()
        mat.lightingModel = .physicallyBased
        mat.diffuse.contents = makeBrushedTitaniumTexture()
        mat.metalness.contents = 0.92
        mat.roughness.contents = makeBrushedRoughnessTexture()
        mat.diffuse.wrapS = .repeat
        mat.diffuse.wrapT = .repeat
        mat.roughness.wrapS = .repeat
        mat.roughness.wrapT = .repeat
        geom.materials = [mat]

        return geom
    }

    private static func makeBrushedTitaniumTexture() -> UIImage {
        let w = 256, h = 256
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: w, height: h))
        return renderer.image { ctx in
            let cg = ctx.cgContext
            for y in 0..<h {
                // Circumferential brushed titanium grain
                let wave = sin(Double(y) * 0.75) * 0.04 + sin(Double(y) * 2.3) * 0.025
                let base = 0.76 + wave
                cg.setFillColor(UIColor(red: base * 0.98, green: base * 0.99, blue: base * 1.02, alpha: 1.0).cgColor)
                cg.fill(CGRect(x: 0, y: y, width: w, height: 1))
            }
        }
    }

    private static func makeBrushedRoughnessTexture() -> UIImage {
        let w = 128, h = 128
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: w, height: h))
        return renderer.image { ctx in
            let cg = ctx.cgContext
            for y in 0..<h {
                let r = 0.24 + (sin(Double(y) * 1.9) * 0.5 + 0.5) * 0.12
                cg.setFillColor(UIColor(white: r, alpha: 1.0).cgColor)
                cg.fill(CGRect(x: 0, y: y, width: w, height: 1))
            }
        }
    }

    private static func makeStudioEnvironmentImage() -> UIImage {
        let size = CGSize(width: 256, height: 128)
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { ctx in
            let cg = ctx.cgContext
            let colors = [
                UIColor(white: 0.98, alpha: 1.0).cgColor,
                UIColor(white: 0.68, alpha: 1.0).cgColor,
                UIColor(white: 0.35, alpha: 1.0).cgColor,
                UIColor(white: 0.55, alpha: 1.0).cgColor
            ] as CFArray
            let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0.0, 0.38, 0.62, 1.0])!
            cg.drawLinearGradient(grad, start: .zero, end: CGPoint(x: 0, y: size.height), options: [])

            // Vertical studio softbox strips for crisp titanium specular bands
            cg.setFillColor(UIColor(white: 1.0, alpha: 0.92).cgColor)
            cg.fill(CGRect(x: 34, y: 12, width: 22, height: 84))
            cg.fill(CGRect(x: 186, y: 16, width: 20, height: 76))
        }
    }
}
