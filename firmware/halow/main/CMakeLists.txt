# The LoRa board's program, from firmware/lora. GitHub's build puts it here. Without it this firmware
# works the same, but doesn't update the LoRa board.
set(lora_program "${CMAKE_CURRENT_LIST_DIR}/lora.bin")
if(NOT EXISTS "${lora_program}")
  set(lora_program "${CMAKE_CURRENT_BINARY_DIR}/lora.bin")
  file(WRITE "${lora_program}" "none")
endif()
idf_component_register(SRCS main.cpp board.cpp sound.cpp home_wifi.cpp bluetooth.c halow_link.c INCLUDE_DIRS . EMBED_FILES "${lora_program}"
                       REQUIRES hopcell_core nvs_flash nvs_sec_provider esp_driver_uart esp_driver_gpio esp_driver_ledc esp_driver_i2c
                                esp_driver_i2s esp_adc esp_timer app_update esp_partition bootloader_support bt mbedtls
                                esp_wifi esp_netif esp_event lwip)
