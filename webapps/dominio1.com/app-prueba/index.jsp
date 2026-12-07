<%@ page contentType="text/plain; charset=UTF-8" pageEncoding="UTF-8" session="false" %><%
    String reqHost = request.getServerName();
    application.log("[dominio1.com/app-prueba] Peticion atendida para Host=" + reqHost + " URI=" + request.getRequestURI());
    System.out.println("[swallowOutput][dominio1.com/app-prueba] System.out capturado para Host=" + reqHost);
%>Dominio: dominio1.com | Contexto: /app-prueba | Host recibido: <%= reqHost %> | Java: <%= System.getProperty("java.version") %>
