Feature: JavaScript SQLite target storage guard

  Scenario: JavaScript target rejects WAL and DELETE file-backed configurations with UnsupportedTargetStorage
    Given a validated SQLite file path "bank.sqlite" on the js target
    When I attempt to open file-backed SQLite databases in WAL and DELETE journal modes
    Then both open attempts fail with UnsupportedTargetStorage for target "js"
