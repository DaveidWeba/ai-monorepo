from {{PACKAGE_NAME}} import greet


def test_greet() -> None:
    assert greet("world") == "Hello from {{PROJECT_NAME}}, world!"
