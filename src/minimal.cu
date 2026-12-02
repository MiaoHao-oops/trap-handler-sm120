#include <cuda_runtime.h>
#include <stdio.h>
#include <stdlib.h>

extern "C" __global__ void minimal_kernel(unsigned int *result,
    unsigned int value)
{
    *result = value + 1U;
}

static void check_cuda(cudaError_t status, const char *operation)
{
    if (status != cudaSuccess) {
        fprintf(stderr, "%s: %s\n", operation, cudaGetErrorString(status));
        exit(EXIT_FAILURE);
    }
}

int main(void)
{
    const unsigned int input = 41U;
    unsigned int result = 0U;
    unsigned int *device_result = NULL;

    check_cuda(cudaMalloc((void **)&device_result, sizeof(*device_result)),
        "cudaMalloc");

    minimal_kernel<<<1, 1>>>(device_result, input);
    check_cuda(cudaGetLastError(), "minimal_kernel launch");
    check_cuda(cudaDeviceSynchronize(), "cudaDeviceSynchronize");
    check_cuda(cudaMemcpy(&result, device_result, sizeof(result),
        cudaMemcpyDeviceToHost), "cudaMemcpy");
    check_cuda(cudaFree(device_result), "cudaFree");

    if (result != input + 1U) {
        fprintf(stderr, "FAIL: expected %u, got %u\n", input + 1U, result);
        return EXIT_FAILURE;
    }

    printf("PASS: minimal_kernel(%u) = %u\n", input, result);

    while(1) ;
    return EXIT_SUCCESS;
}
