package {{GO_PACKAGE}}

import "fmt"

// Greet returns a greeting from this project.
func Greet(name string) string {
	return fmt.Sprintf("Hello from {{PROJECT_NAME}}, %s!", name)
}
