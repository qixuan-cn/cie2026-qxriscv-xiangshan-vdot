#=============================================================================
# RiscvTpu V1.5 PCIe 驱动 kbuild
#
# 用法（构建产物建议放到 build/kdrv，见 scripts/kdrv_test.sh）：
#   make -C /lib/modules/$(uname -r)/build M=$(pwd) modules
#   make -C /lib/modules/$(uname -r)/build M=$(pwd) clean
#=============================================================================
obj-m += tpu_pci.o

ccflags-y += -Wall

KDIR ?= /lib/modules/$(shell uname -r)/build

all:
	$(MAKE) -C $(KDIR) M=$(CURDIR) modules

clean:
	$(MAKE) -C $(KDIR) M=$(CURDIR) clean

.PHONY: all clean
