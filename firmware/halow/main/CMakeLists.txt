idf_component_register(SRCS main.cpp board.cpp sound.cpp bluetooth.c halow_link.c INCLUDE_DIRS .
                       REQUIRES hopcell_core nvs_flash nvs_sec_provider esp_driver_uart esp_driver_gpio esp_driver_ledc esp_driver_i2c
                                esp_driver_i2s esp_adc esp_timer app_update esp_partition bootloader_support bt mbedtls)
