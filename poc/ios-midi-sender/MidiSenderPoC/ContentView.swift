import SwiftUI
import CoreMotion

struct ContentView: View {
    @Bindable var model: MidiSenderViewModel
    @State private var motionManager = CMMotionManager()
    @State private var steeringPitchBaseline: Double?
    @State private var filteredSteering: Double = 0
    @State private var brakeTouchPoint = UnitPoint(x: 0.5, y: 0.5)
    @State private var throttleTouchPoint = UnitPoint(x: 0.5, y: 0.5)

    @State private var throttle: CGFloat = 0
    @State private var brake: CGFloat = 0
    @State private var drsActive = false
    @State private var paused = false
    @State private var gear = 1

    private let gold = Color(red: 0.91, green: 0.75, blue: 0.47)
    private let graphite = Color(red: 0.025, green: 0.03, blue: 0.045)
    private let panel = Color(red: 0.075, green: 0.09, blue: 0.12)
    private let green = Color(red: 0.05, green: 0.78, blue: 0.48)
    private let red = Color(red: 0.94, green: 0.20, blue: 0.22)

    var body: some View {
        GeometryReader { geo in
            ZStack {
                graphite.ignoresSafeArea()

                controllerPanel
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                if paused {
                    pauseOverlay
                }
                if !model.isConnected {
                    pairingOverlay
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .ignoresSafeArea(.container, edges: .all)
        .preferredColorScheme(.dark)
        .statusBarHidden()
        .onAppear {
            model.keepScreenAwake = true
            startTiltSteering()
            model.autoConnectIfPaired()
        }
        .onDisappear {
            stopTiltSteering()
            model.keepScreenAwake = false
        }
        .onChange(of: throttle) { _, value in
            model.updatePressureControls(throttle: Double(value), brake: Double(brake))
        }
        .onChange(of: brake) { _, value in
            model.updatePressureControls(throttle: Double(throttle), brake: Double(value))
        }
    }

    private var controllerPanel: some View {
        GeometryReader { geo in
            VStack(spacing: 0) {
                topBar
                    .frame(height: geo.size.height * 0.16)
                    .padding(.horizontal, 15)

                HStack(spacing: 10) {
                    pressureControl(
                        title: "BRAKE",
                        value: $brake,
                        touchPoint: $brakeTouchPoint,
                        color: red,
                        alignment: .leading
                    )
                    .frame(maxWidth: .infinity)

                    centerControls
                        .frame(maxWidth: .infinity)
                        .frame(maxHeight: .infinity)

                    pressureControl(
                        title: "THROTTLE",
                        value: $throttle,
                        touchPoint: $throttleTouchPoint,
                        color: green,
                        alignment: .trailing
                    )
                    .frame(maxWidth: .infinity)
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 9)
                .frame(maxHeight: .infinity)
            }
            .background {
                GeometryReader { backgroundGeometry in
                    ZStack {
                        graphite

                        HStack(spacing: 0) {
                            RadialGradient(
                                colors: [
                                    red.opacity(brake * 0.98),
                                    red.opacity(brake * 0.72),
                                    red.opacity(brake * 0.30),
                                    .clear
                                ],
                                center: brakeTouchPoint,
                                startRadius: 0,
                                endRadius: max(
                                    backgroundGeometry.size.width * 0.65,
                                    backgroundGeometry.size.height * 0.85
                                )
                            )
                            .frame(maxWidth: .infinity, maxHeight: .infinity)

                            RadialGradient(
                                colors: [
                                    green.opacity(throttle * 0.98),
                                    green.opacity(throttle * 0.72),
                                    green.opacity(throttle * 0.30),
                                    .clear
                                ],
                                center: throttleTouchPoint,
                                startRadius: 0,
                                endRadius: max(
                                    backgroundGeometry.size.width * 0.65,
                                    backgroundGeometry.size.height * 0.85
                                )
                            )
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                }
            }

        }
    }

    private var topBar: some View {
        HStack {
            Button {
                drsActive.toggle()
                model.sendAction("drs")
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "wind")
                    Text("DRS")
                }
                .font(.system(size: 9, weight: .bold))
                .tracking(1)
                .foregroundStyle(drsActive ? green : gold)
                .padding(.horizontal, 13)
                .padding(.vertical, 7)
                .background(panel, in: Capsule())
                .overlay {
                    Capsule().stroke(
                        drsActive ? green.opacity(0.7) : gold.opacity(0.2),
                        lineWidth: 1
                    )
                }
            }
            .buttonStyle(.plain)

            Spacer()

            HStack(spacing: 5) {
                Circle()
                    .fill(model.isConnected ? green : Color.orange)
                    .frame(width: 5, height: 5)

                Text(model.isConnected ? "CONNECTED" : "LOCAL MODE")
                    .font(.system(size: 7, weight: .bold))
                    .tracking(1)
                    .foregroundStyle(model.isConnected ? green : .orange)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(panel, in: Capsule())

            Spacer()

            Button {
                paused.toggle()
                model.sendAction("pause")
                if paused {
                    brake = 0
                    throttle = 0
                    model.updatePressureControls(throttle: 0, brake: 0)
                    model.updateSteering(0)
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: paused ? "play.fill" : "pause.fill")
                    Text(paused ? "RESUME" : "PAUSE")
                }
                .font(.system(size: 8, weight: .bold))
                .tracking(0.8)
                .foregroundStyle(.white.opacity(0.75))
                .padding(.horizontal, 11)
                .padding(.vertical, 7)
                .background(panel, in: Capsule())
            }
            .buttonStyle(.plain)
        }
    }

    private var centerControls: some View {
        VStack(spacing: 7) {
            speedHUD

            steeringControl
                .frame(maxWidth: 190)
                .frame(maxHeight: .infinity)

            HStack(spacing: 8) {
                gearButton(title: "GEAR DOWN", symbol: "minus") {
                    if gear > 1 {
                        gear -= 1
                        model.sendAction("gearDown")
                    }
                }
                gearButton(title: "GEAR UP", symbol: "plus") {
                    if gear < 8 {
                        gear += 1
                        model.sendAction("gearUp")
                    }
                }
            }
            .frame(height: 39)
        }
        .padding(.vertical, 3)
    }

    private var speedHUD: some View {
        VStack(spacing: 0) {
            Text("0")
                .font(.system(size: 27, weight: .light))
                .monospacedDigit()
                .foregroundStyle(.white)

            Text("KM/H")
                .font(.system(size: 6, weight: .bold))
                .tracking(1.5)
                .foregroundStyle(gold)
        }
        .frame(width: 65, height: 49)
        .background(panel, in: RoundedRectangle(cornerRadius: 11))
        .overlay {
            RoundedRectangle(cornerRadius: 11)
                .stroke(Color.white.opacity(0.07), lineWidth: 1)
        }
    }

    private var steeringControl: some View {
        GeometryReader { geo in
            ZStack {
                Color.clear
                    .contentShape(Rectangle())

                VStack(spacing: 7) {
                    HStack(spacing: 5) {
                        Image(systemName: "steeringwheel")
                        Text("TILT STEER")
                        Image(systemName: "steeringwheel")
                    }
                    .font(.system(size: 8, weight: .semibold))
                    .tracking(1.3)
                    .foregroundStyle(.white.opacity(0.65))

                    ZStack {
                        Capsule()
                            .fill(Color.white.opacity(0.17))
                            .frame(height: 2)

                        Capsule()
                            .fill(gold.opacity(0.30))
                            .frame(width: 2, height: 17)

                        Circle()
                            .fill(gold.opacity(0.22))
                            .frame(width: 30, height: 30)

                        Circle()
                            .fill(gold)
                            .frame(width: 8, height: 8)
                            .offset(
                                x: CGFloat(model.steering) *
                                max(0, geo.size.width / 2 - 18)
                            )
                            .shadow(color: gold.opacity(0.8), radius: 8)
                    }
                    .frame(height: 32)

                    Text(String(format: "%+.0f°", model.steering * 45))
                        .font(.system(size: 9, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(gold)

                    Text("LIVE MOTION")
                        .font(.system(size: 6, weight: .bold))
                        .tracking(1.5)
                        .foregroundStyle(.white.opacity(0.35))
                }
                .padding(.horizontal, 8)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        guard !paused else { return }
                        let normalized =
                            (gesture.location.x / max(geo.size.width, 1)) * 2 - 1
                        model.updateSteering(Double(min(1, max(-1, normalized))))
                    }
                    .onEnded { _ in
                        // Physical tilt remains active after touch is released.
                    }
            )
        }
    }

    private func startTiltSteering() {
        guard motionManager.isDeviceMotionAvailable else {
            print("Aurelia Drive: Device Motion is unavailable")
            return
        }

        steeringPitchBaseline = nil
        filteredSteering = 0
        motionManager.deviceMotionUpdateInterval = 1.0 / 60.0

        motionManager.startDeviceMotionUpdates(
            using: .xArbitraryZVertical,
            to: .main
        ) { motion, error in
            guard let motion, error == nil else { return }

            // Pitch tracks left/right tilt in the tested phone orientation.
            // Forward/backward movement is excluded from this measurement.
            let currentPitch = motion.attitude.pitch

            // Calibrate the user's natural holding angle at startup.
            if steeringPitchBaseline == nil {
                steeringPitchBaseline = currentPitch
                return
            }

            guard let baseline = steeringPitchBaseline else { return }

            if paused {
                filteredSteering = 0
                model.updateSteering(0)
                return
            }

            // Wrap the difference so crossing +/- pi does not cause a jump.
            let difference = atan2(
                sin(currentPitch - baseline),
                cos(currentPitch - baseline)
            )

            let deadzone = 0.018
            let magnitude = abs(difference)
            let adjustedAngle = magnitude > deadzone
                ? (magnitude - deadzone) * (difference < 0 ? -1 : 1)
                : 0

            // Full steering at approximately 17 degrees of roll.
            let fullLockAngle = 0.30
            let target = min(1, max(-1, adjustedAngle / fullLockAngle))

            // High responsiveness with only light jitter filtering.
            filteredSteering += (target - filteredSteering) * 0.72

            model.updateSteering(filteredSteering)
        }
    }

    private func stopTiltSteering() {
        motionManager.stopDeviceMotionUpdates()
        steeringPitchBaseline = nil
        filteredSteering = 0
        model.updateSteering(0)
    }

    private func pressureControl(
        title: String,
        value: Binding<CGFloat>,
        touchPoint: Binding<UnitPoint>,
        color: Color,
        alignment: HorizontalAlignment
    ) -> some View {
        GeometryReader { geo in
            ZStack {
                Color.clear

                VStack(alignment: alignment, spacing: 5) {
                    Spacer()

                    Text(title)
                        .font(.system(size: 9, weight: .semibold))
                        .tracking(2.0)
                        .foregroundStyle(.white.opacity(0.88))
                        .shadow(color: color.opacity(value.wrappedValue * 0.7), radius: 12)
                }
                .padding(11)
            }
            .contentShape(Rectangle())
            .simultaneousGesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        guard !paused else { return }

                        let x = min(1, max(0, gesture.location.x / max(geo.size.width, 1)))
                        let y = min(1, max(0, gesture.location.y / max(geo.size.height, 1)))
                        touchPoint.wrappedValue = UnitPoint(x: x, y: y)
                    }
            )
            .onLongPressGesture(
                minimumDuration: 0,
                maximumDistance: 10_000,
                pressing: { isPressing in
                    value.wrappedValue = (!paused && isPressing) ? 1 : 0
                },
                perform: {}
            )
        }
        .accessibilityLabel(title)
    }

    private func gearButton(
        title: String,
        symbol: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.system(size: 10, weight: .medium))

                Text(title)
                    .font(.system(size: 7, weight: .bold))
                    .tracking(0.5)
            }
            .foregroundStyle(.white.opacity(0.72))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(panel, in: RoundedRectangle(cornerRadius: 9))
            .overlay {
                RoundedRectangle(cornerRadius: 9)
                    .stroke(gold.opacity(0.18), lineWidth: 1)
            }
        }
        .buttonStyle(.plain)
    }

    private var pairingOverlay: some View {
        ZStack {
            Color.black.opacity(0.88).ignoresSafeArea()

            VStack(spacing: 10) {
                // Scrollable content: fields remain reachable on short screens.
                ScrollView {
                    VStack(spacing: 12) {
                        Image(systemName: "antenna.radiowaves.left.and.right")
                            .font(.system(size: 27, weight: .light))
                            .foregroundStyle(gold)

                        Text("CONNECT TO MAC")
                            .font(.system(size: 14, weight: .bold))
                            .tracking(2)
                            .foregroundStyle(.white)

                        Text("Connect your iPhone and Mac to the same Wi-Fi network.")
                            .font(.system(size: 10))
                            .foregroundStyle(.white.opacity(0.6))
                            .multilineTextAlignment(.center)

                        TextField("Mac IP address", text: $model.serverHost)
                            .font(.system(size: 13, weight: .medium))
                            .keyboardType(.decimalPad)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .padding(11)
                            .background(graphite, in: RoundedRectangle(cornerRadius: 9))

                        SecureField("6-digit pairing code", text: $model.pairingCodeInput)
                            .font(.system(size: 13, weight: .medium))
                            .keyboardType(.numberPad)
                            .textContentType(.oneTimeCode)
                            .padding(11)
                            .background(graphite, in: RoundedRectangle(cornerRadius: 9))

                        Text(model.connectionMessage)
                            .font(.system(size: 9, weight: .medium))
                            .foregroundStyle(model.isConnecting ? gold : .white.opacity(0.65))
                            .multilineTextAlignment(.center)
                            .lineLimit(2)

                        if model.hasSavedSession {
                            Button("RESET SAVED PAIRING") {
                                model.forgetPairedSession()
                            }
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(.white.opacity(0.55))
                            .buttonStyle(.plain)
                        }
                    }
                    .frame(maxWidth: 330)
                    .padding(.vertical, 8)
                }
                .scrollIndicators(.hidden)
                .frame(maxHeight: .infinity)

                // Pinned action: stays outside the scroll view.
                Button {
                    model.connectToServer()
                } label: {
                    HStack(spacing: 7) {
                        if model.isConnecting {
                            ProgressView()
                                .tint(graphite)
                                .scaleEffect(0.8)
                        }

                        Text(model.isConnecting ? "CONNECTING..." : "PAIR CONTROLLER")
                            .font(.system(size: 10, weight: .bold))
                            .tracking(1.1)
                    }
                    .foregroundStyle(graphite)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(gold, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(model.isConnecting)
            }
            .frame(maxWidth: 330)
            .frame(maxHeight: .infinity)
            .padding(18)
            .background(panel, in: RoundedRectangle(cornerRadius: 18))
            .overlay {
                RoundedRectangle(cornerRadius: 18)
                    .stroke(gold.opacity(0.3), lineWidth: 1)
            }
            .padding(16)
        }
    }

    private var pauseOverlay: some View {
        ZStack {
            Color.black.opacity(0.72).ignoresSafeArea()

            VStack(spacing: 12) {
                Image(systemName: "pause.circle")
                    .font(.system(size: 36, weight: .light))
                    .foregroundStyle(gold)

                Text("SESSION PAUSED")
                    .font(.system(size: 13, weight: .bold))
                    .tracking(2)
                    .foregroundStyle(.white)

                Button {
                    paused = false
                    model.sendAction("pause")
                } label: {
                    Text("RESUME DRIVE")
                        .font(.system(size: 9, weight: .bold))
                        .tracking(1.2)
                        .foregroundStyle(graphite)
                        .padding(.horizontal, 23)
                        .padding(.vertical, 10)
                        .background(gold, in: Capsule())
                }
                .buttonStyle(.plain)
            }
            .padding(25)
            .background(panel, in: RoundedRectangle(cornerRadius: 17))
            .overlay {
                RoundedRectangle(cornerRadius: 17)
                    .stroke(gold.opacity(0.3), lineWidth: 1)
            }
        }
    }
}
