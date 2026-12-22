package main

import (
	"bytes"
	"os"
	"testing"
	"unsafe"
)

func TestPagesGrowShrinkAndFree(t *testing.T) {
	page := os.Getpagesize()
	data := pages(nil, 5)
	copy(data, "photo")
	for _, size := range []int{page - 1, page + 1, 10*page + 3, 3 * page, 5} {
		data = pages(data, size)
		if len(data) != size || cap(data) != size || string(data[:5]) != "photo" {
			t.Fatalf("size %d: %d bytes that begin with %q", size, len(data), data[:min(5, len(data))])
		}
		copy(data[5:], bytes.Repeat([]byte{1}, size)) // every byte can be written
	}
	if uintptr(unsafe.Pointer(unsafe.SliceData(data)))%uintptr(page) != 0 {
		t.Error("the block does not start on a page, so munmap would refuse it")
	}
	if pages(data, 0) != nil {
		t.Error("a freed block is not nil")
	}
}
