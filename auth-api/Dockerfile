# Etapa 1: compilar con Maven
FROM maven:3.9-eclipse-temurin-17 AS build
WORKDIR /app
COPY pom.xml .
COPY src ./src
RUN mvn -q package -DskipTests

# Etapa 2: imagen final, solo con Java para ejecutar
FROM eclipse-temurin:17-jre
WORKDIR /app
COPY --from=build /app/target/auth-api.jar app.jar
ENV DB_PATH=/data/auth.db
EXPOSE 8001
CMD ["java", "-jar", "app.jar"]
