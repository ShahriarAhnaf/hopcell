#include <Arduino.h>

#define main hopcell_run_tests
#include "../../../core/tests/tests.cpp"
#undef main

SET_LOOP_TASK_STACK_SIZE(48 * 1024);

void setup() {
  Serial.begin(115200);
  delay(3000);
  printf("HopCell self-test\n");
  unsigned long start = millis();
  int failed = hopcell_run_tests();
  printf("%s in %lu ms\n", failed ? "FAILED" : "PASSED", millis() - start);
}

void loop() { delay(1000); }
