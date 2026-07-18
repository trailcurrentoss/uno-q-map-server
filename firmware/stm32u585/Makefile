# arduino-cli path — Arduino's own supported CLI, an alternative to
# PlatformIO. Both toolchains build the same UnoQGnssBridge/ sketch.
#
# One-time setup:
#   arduino-cli core update-index
#   arduino-cli core install arduino:UnoQ    # verify exact name with:
#                                            # arduino-cli core search unoq
#   arduino-cli lib install "DFRobot_GNSS" "ArduinoJson"
#
# Then, from this directory:
#   make               # build
#   make upload PORT=/dev/ttyACM0   # flash the MCU
#   make monitor PORT=/dev/ttyACM0

# The FQBN as-shipped is a best-guess and will need verification
# against the actual `arduino:UnoQ` package. Override at invocation:
#   make FQBN=arduino:UnoQ:unoq_mcu
FQBN  ?= arduino:UnoQ:mcu
PORT  ?= /dev/ttyACM0
SKETCH := UnoQGnssBridge

.PHONY: build upload monitor clean deps

deps:
	arduino-cli core update-index
	arduino-cli lib install "DFRobot_GNSS" "ArduinoJson"
	@echo "core install: run 'arduino-cli core install arduino:UnoQ' if not done"

build:
	arduino-cli compile --fqbn $(FQBN) $(SKETCH)

upload:
	arduino-cli upload --fqbn $(FQBN) --port $(PORT) $(SKETCH)

monitor:
	arduino-cli monitor --port $(PORT) -c baudrate=115200

clean:
	rm -rf $(SKETCH)/build
