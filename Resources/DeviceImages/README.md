# Device images

Pictures shown on the notch when a Bluetooth device connects, for models
macOS has no product art for. Apple and Beats devices (AirPods, Magic Keyboard,
Magic Mouse…) already use the pictures from macOS's Bluetooth settings.

Name each file `<vendorID>-<productID>.png` with **decimal** ids, on a
transparent background, about 512×512. Dark products need a little extra
brightness to show up on the black notch. `build.sh` copies them into the app.

| File | Device |
| --- | --- |
| `1356-3416.png` | Sony WH-1000XM4 (black) |
| `1133-45108.png` | Logitech MX Master 3S (graphite) |

These are the manufacturers' product photos, trimmed to the product, fitted
into 512×512 and brightened a little so a black product still shows on the
black notch. They belong to Sony and Logitech.

To find a device's ids, run `system_profiler SPBluetoothDataType`. It prints
them in hex (`Vendor ID: 0x054C`, `Product ID: 0x0D58`); convert them with
`printf '%d-%d\n' 0x054C 0x0D58`.

To add a picture without rebuilding, put it in
`~/Library/Application Support/DynamicNotch/DeviceImages/` instead. Files there
take precedence over the ones shipped with the app.
