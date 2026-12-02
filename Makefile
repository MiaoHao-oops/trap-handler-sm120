CUDA_HOME ?= /usr/local/cuda
NVCC := $(CUDA_HOME)/bin/nvcc
NVDISASM := $(CUDA_HOME)/bin/nvdisasm
CUOBJDUMP := $(CUDA_HOME)/bin/cuobjdump
ARCH ?= sm_120
BUILD_DIR ?= build
NVCCFLAGS := -std=c++17 -O2 -lineinfo -arch=$(ARCH)

.PHONY: all clean
.DELETE_ON_ERROR:

all: $(BUILD_DIR)/minimal $(BUILD_DIR)/minimal.sass $(BUILD_DIR)/minimal.executable.sass

$(BUILD_DIR):
	mkdir -p $@

$(BUILD_DIR)/minimal: src/minimal.cu Makefile | $(BUILD_DIR)
	$(NVCC) $(NVCCFLAGS) -Xcompiler=-Wall,-Wextra -o $@ $<

$(BUILD_DIR)/minimal.cubin: src/minimal.cu Makefile | $(BUILD_DIR)
	$(NVCC) $(NVCCFLAGS) --cubin -o $@ $<

$(BUILD_DIR)/minimal.sass: $(BUILD_DIR)/minimal.cubin
	$(NVDISASM) --print-code --print-line-info --print-instruction-encoding $< > $@

$(BUILD_DIR)/minimal.executable.sass: $(BUILD_DIR)/minimal
	$(CUOBJDUMP) --dump-sass $< > $@

clean:
	$(RM) $(BUILD_DIR)/minimal $(BUILD_DIR)/minimal.cubin $(BUILD_DIR)/minimal.sass $(BUILD_DIR)/minimal.executable.sass
