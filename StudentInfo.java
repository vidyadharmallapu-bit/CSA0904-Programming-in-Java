import java.util.Scanner;

public class StudentInfo {
    public static void main(String[] args) {
        Scanner sc = new Scanner(System.in);

        System.out.print("Enter Name: ");
        String name = sc.nextLine();

        System.out.print("Enter Register Number: ");
        String regNo = sc.nextLine();

        System.out.print("Enter Age: ");
        int age = sc.nextInt();

        System.out.println("\n--- Details ---");
        System.out.println("Name: " + name);
        System.out.println("Register Number: " + regNo);
        System.out.println("Age: " + age);

        sc.close();
    }
}
