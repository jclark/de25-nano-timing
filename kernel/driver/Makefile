# Build the MCTC driver against the kernel build tree KDIR, with the results in OUT. ../build.sh
# sets both, and makes the package. MO, which keeps the results out of this directory, needs
# Linux 6.13 or later. DKMS does not use this file.
KDIR ?= /lib/modules/$(shell uname -r)/build
OUT ?= $(abspath $(CURDIR)/../../build/kernel/obj)

all:
	mkdir -p $(OUT)
	$(MAKE) -C $(KDIR) M=$(CURDIR) MO=$(OUT) W=1 modules

clean:
	rm -rf $(OUT)

.PHONY: all clean
