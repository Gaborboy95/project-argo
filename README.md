<div align="center">

# Project Argo

**Linux infotainment for the dashboard.**<br>
Android Auto, CarPlay, calls and vehicle controls on one touchscreen.

[Get started](docs/setup.md) · [Hardware compatibility](docs/status.md) · [Vehicle integrations](docs/vehicle-integrations.md)

</div>

![Argo home screen at idle, with the media drawer and persistent climate and volume controls](docs/media/dashboard.webp)

## In the driver's seat

Connect your phone over USB or Wi-Fi and open its apps on the centre display. Pull up the media drawer for playback controls, swipe the artwork to skip a track, or open the app launcher to switch tasks. Climate and volume stay within reach in the bottom bar.

| Apps | Climate |
| --- | --- |
| ![Argo app launcher and dock](docs/media/apps.webp) | ![Dual-zone climate panel open in simulation](docs/media/climate.webp) |
| Pin favourites and return to recently opened apps. | Adjust the two zones and fan. The vehicle profile supplies the available controls and confirms changes. |

<table><tr><td width="29%"><img src="docs/media/phone.webp" alt="Recent calls on the Argo Phone page with example contacts"></td><td>

**Phone and audio**<br>
Browse recent calls, contacts or the keypad. An incoming call takes the media strip so the projected app can stay visible. The phone must grant access to its call history. [Media and phone guide](docs/media.md)

**Navigation**<br>
Use the maps on your phone through projection. Argo can also show the next turn, distance and lane data when the phone supplies them. A vehicle plugin can forward those instructions to the instrument cluster. Secondary map video defaults to off. [Android Auto](docs/wireless.md) · [CarPlay](docs/carplay.md)

**Vehicle controls**<br>
Use the generic profile to try Argo on a desk. On a vehicle, Veloce plugins translate steering buttons, rotary input and CAN signals. An assigned rear camera can open automatically in reverse. [Vehicle integration](docs/vehicle-integrations.md) · [Camera setup](tool/camera/README.md)

</td></tr></table>

## Run Argo

Follow the [setup guide](docs/setup.md) to install a matching IVI Homescreen runtime and configure your receiver. From a configured graphical session, start Argo with:

```sh
systemctl --user start argo.target
```

Open **Settings → Devices** to connect your phone. For a first look on a Linux desktop, follow the [Flutter development setup](docs/setup.md#desktop-and-simulation). The desktop runner can exercise the shell and simulated controls. Native projection and camera surfaces use IVI Homescreen.

## Developer guides

| Task | Start here |
| --- | --- |
| Configure a deployment and select devices | [Configuration](docs/configuration.md) · [Tested hardware and limitations](docs/status.md) |
| Build Argo and the native receivers | [Architecture](docs/architecture.md) · [Native projection](tool/projection/README.md) · [Standard runtime](tool/release/README.md) |
| Add controls for a vehicle | [Veloce examples](tool/vehicle_integrations/README.md) · [Audio](tool/audio/README.md) · [Host power](tool/host_power/README.md) |
| Contribute a change | [Contributing](CONTRIBUTING.md) · [Standard Edition](docs/standard-edition.md) |

Argo's native CarPlay, iAP2 and MFi work draws on **LIVI** by f-io / Lasse Heitgres and its contributors. [Credits](CREDITS.md) · [Protocol provenance](docs/carplay-livi-review.md)
