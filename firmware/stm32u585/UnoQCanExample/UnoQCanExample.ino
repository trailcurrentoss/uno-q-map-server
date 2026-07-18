// UnoQCanExample - classic CAN 2.0 on the Uno Q's STM32U585.
//
// Sends one 8-byte frame per loop iteration at ID 0x123 and prints any
// received frames matching that same ID. Classic CAN only - the FDCAN
// peripheral is used in its non-FD mode (.flags = 0).
//
// Wiring
//   D4 / PA12 -> CAN transceiver TXD
//   D5 / PA11 -> CAN transceiver RXD
//   GND       -> transceiver GND
//   3V3       -> transceiver VCC (or 5V, depending on transceiver)
// Terminate the bus with 120 ohm at each end. Verified on the forum
// against a Teensy 4.1 running FlexCAN_T4 at the same bitrate.
//
// Enabling CAN on this board is a *core-level* change. The stock
// Arduino Zephyr core for the Uno Q does not enable the FDCAN driver
// or route PA11/PA12 to it. Apply the overrides in
// ../zephyr-core-overrides/ and rebuild the core before this sketch
// will compile. See ../README-CAN.md for the full flow.
//
// Based on Merlin513's working example in
// https://forum.arduino.cc/t/trying-to-get-fdcan-working-on-the-uno-q/1431867/11

extern "C" {
#include <zephyr/kernel.h>
#include <zephyr/device.h>
#include <zephyr/drivers/can.h>
}

// RX queue - up to 8 frames buffered between loop() iterations.
K_MSGQ_DEFINE(rx_msgq, sizeof(struct can_frame), 8, 4);

static const struct device *can_dev = nullptr;

static constexpr uint32_t CAN_BITRATE = 500000;  // 500 kbit/s classic
static constexpr uint32_t CAN_FILTER_ID = 0x123;
static constexpr uint32_t CAN_TX_ID = 0x123;

void setup() {
    Serial.begin(115200);
    delay(2000);

    can_dev = DEVICE_DT_GET(DT_CHOSEN(zephyr_canbus));
    if (!device_is_ready(can_dev)) {
        printk("FDCAN1 not ready\n");
        while (1) delay(1000);
    }

    int ret = can_set_bitrate(can_dev, CAN_BITRATE);
    if (ret != 0) {
        printk("Failed to set bitrate (%d)\n", ret);
        while (1) delay(1000);
    }

    ret = can_start(can_dev);
    if (ret != 0) {
        printk("Failed to start CAN (%d)\n", ret);
        while (1) delay(1000);
    }

    struct can_filter filter = {
        .id = CAN_FILTER_ID,
        .mask = CAN_STD_ID_MASK,
        .flags = 0,  // standard 11-bit ID
    };
    int filter_id = can_add_rx_filter_msgq(can_dev, &rx_msgq, &filter);
    if (filter_id < 0) {
        printk("Failed to add filter (%d)\n", filter_id);
        while (1) delay(1000);
    }

    printk("CAN up at %u bps, filter=%d\n", (unsigned)CAN_BITRATE, filter_id);
}

void loop() {
    struct can_frame tx = {
        .id = CAN_TX_ID,
        .dlc = 8,
        .flags = 0,  // classic CAN 2.0 - no FDF, no BRS
        .data = {0xDE, 0xAD, 0xBE, 0xEF, 0x11, 0x22, 0x33, 0x44},
    };

    int ret = can_send(can_dev, &tx, K_NO_WAIT, nullptr, nullptr);
    if (ret != 0) {
        printk("TX failed (%d)\n", ret);
    }

    struct can_frame rx;
    while (k_msgq_get(&rx_msgq, &rx, K_NO_WAIT) == 0) {
        printk("RX: ID=0x%03x DLC=%d Flags=0x%x Data:",
               rx.id, rx.dlc, rx.flags);
        for (int i = 0; i < rx.dlc; i++) {
            printk(" %02x", rx.data[i]);
        }
        printk("\n");
    }

    delay(100);
}
