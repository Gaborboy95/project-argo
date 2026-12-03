# Project Argo

Argo is a Linux infotainment application for ivi-homescreen. It projects Android Auto and CarPlay, plays phone audio, handles calls and displays vehicle data. The built-in `generic` profile works without a vehicle. External Veloce Lua plugins translate vehicle-specific inputs into signals Argo understands.

## Run Argo

For a first installation, follow the [setup guide](docs/setup.md) to install the matching runtime, select a release and configure the phone receiver. Start the selected release from your graphical session.

```sh
systemctl --user start argo.target
```

Use **Settings → Devices** to pair or connect a phone. Select **Settings → Application → Quit Argo** to end the session. For a desktop-only development run, use the [Flutter setup](docs/setup.md#desktop-and-simulation).

## Capabilities

- **Projection and navigation.** Connect over USB or Wi-Fi. Maps run on the central screen. Home and Media show turns, distances and lane guidance supplied by the phone. A vehicle plugin can read this guidance for the instrument cluster. Secondary map video is disabled by default. [Android Auto](docs/wireless.md) · [CarPlay](docs/carplay.md)
- **Dashboard and media.** Drag the floating player to resize it, or swipe its artwork to change tracks. Media selects the audio source and shows Now Playing. Android Auto, CarPlay, Bluetooth music and optional AirPlay audio share output and focus controls. [Media, calls and voice input](docs/media.md)
- **Phone.** Open recent calls, contacts or the keypad. An incoming hands-free call appears in the media strip. Approve Bluetooth call-history sharing on the phone to load its entries.
- **Service Mode demo.** Open Settings → Vehicle and hold the model name. Expand a module to inspect its sample readings and stored events.
- **Vehicle controls.** Veloce handles steering buttons, rotary input and CAN decoding. The vehicle profile defines climate controls and reports their confirmed values. An assigned rear camera can open automatically on a fresh reverse signal. [Vehicle integration guide](docs/vehicle-integrations.md) · [Camera setup](tool/camera/README.md)

## Documentation

| Task | Guide |
| --- | --- |
| Configure a deployment or check supported hardware | [Configuration](docs/configuration.md) · [Compatibility and tested scope](docs/status.md) |
| Build the native receivers and IHS renderer | [Projection build guide](tool/projection/README.md) |
| Try a sample plugin or hardware control | [Vehicle examples](tool/vehicle_integrations/README.md) · [Audio](tool/audio/README.md) · [Host power](tool/host_power/README.md) |
| Contribute or choose an application edition | [Architecture](docs/architecture.md) · [Standard Edition](docs/standard-edition.md) · [Contributing](CONTRIBUTING.md) |

## Acknowledgements

Argo's native CarPlay, iAP2 and MFi work draws on LIVI by f-io / Lasse Heitgres and its contributors. [Credits](CREDITS.md) · [Protocol references and provenance](docs/carplay-livi-review.md)
